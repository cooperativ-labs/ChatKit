import ChatCore
import SwiftUI

/// Read-only text a reader can select any part of.
///
/// On iOS, `.textSelection(.enabled)` only offers to copy a whole `Text`. A
/// non-editable `UITextView` gives the system's selection handles, loupe and
/// edit menu (Copy, Look Up, Translate, Share) over any range.
///
/// A quotable one also offers "Ask about this" for one contiguous range,
/// when it sits in an agent's reply inside a conversation that has quoting
/// on. Message actions, when offered, appear in their own submenu.
struct ChatSelectableText: View {
    /// A paragraph, optionally led by a list marker and indented by depth.
    struct Line: Equatable {
        var marker: String?
        var depth = 0
        var text: AttributedString
    }

    enum Tone: Equatable {
        case primary
        case secondary
        case failure
    }

    struct Style: Equatable {
        var font = ChatFontSpec()
        var tone = Tone.primary
        /// When false, lines keep their length and the view is as wide as
        /// its longest line; the caller scrolls it.
        var wraps = true
    }

    let lines: [Line]
    let style: Style
    /// Whether this text may be quoted at all. The surroundings decide the
    /// rest: an agent's reply, and a conversation that offers quoting.
    var quotable = false
    var isPrompt = false

    init(_ text: AttributedString, style: Style = Style(), quotable: Bool = false, isPrompt: Bool = false) {
        self.init(lines: [Line(text: text)], style: style, quotable: quotable)
        self.isPrompt = isPrompt
    }

    init(lines: [Line], style: Style = Style(), quotable: Bool = false) {
        self.lines = lines
        self.style = style
        self.quotable = quotable
    }

    #if canImport(UIKit)
    @Environment(\.chatReadingRowID) private var readingRowID
    @Environment(\.chatReadingTextSource) private var readingSource
    @Environment(\.chatReadingViewport) private var readingViewport
    @Environment(\.chatFonts) private var fonts
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var readingLayout = ChatTextReadingLayout()

    var body: some View {
        ChatTextView(lines: lines, style: style, quotable: quotable, isPrompt: isPrompt,
                     readingLayout: readingSource == nil || readingRowID == nil ? nil : readingLayout)
            .background {
                if let source = readingSource, let rowID = readingRowID, let readingViewport {
                    GeometryReader { geometry in
                        let marker = ChatReadingText.Marker(rowID: rowID, document: source.document, blockID: source.blockID)
                        let bounds = geometry.frame(in: .named("conversation.transcript.scroll"))
                        Color.clear.preference(key: ChatReadingGeometryKey.self, value: .init(textFrames: [
                            marker: .init(marker: marker, source: source, bounds: bounds,
                                          fonts: fonts, legibilityWeight: legibilityWeight,
                                          offsetAt: { readingLayout.offset(at: $0, source: source, viewport: readingViewport) },
                                          rectAt: { readingLayout.rect(at: $0, source: source, viewport: readingViewport) })
                        ]))
                    }
                }
            }
    }
    #else
    @Environment(\.chatActionTarget) private var actionTarget
    @Environment(\.chatColors) private var colors
    @Environment(\.chatTypography) private var typography
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let fonts = ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let marker = line.marker { Text(marker).foregroundStyle(.secondary) }
                    Text(fonts.inline(line.text, style.font))
                }
                .padding(.leading, CGFloat(line.depth) * 16)
            }
        }
        .font(fonts.font(style.font))
        .foregroundStyle(color)
        .fixedSize(horizontal: !style.wraps, vertical: false)
        .textSelection(.enabled)
        .modifier(ChatRowActionPresenter(target: actionTarget))
    }

    private var color: Color {
        switch style.tone {
        case .primary: colors.text ?? .primary
        case .secondary: colors.secondaryText ?? .secondary
        case .failure: colors.failure
        }
    }
    #endif
}

#if canImport(UIKit)
import UIKit

/// Reads the existing TextKit layout without setting a selection or
/// switching the prose view from TextKit 2 into compatibility mode.
@MainActor
final class ChatTextReadingLayout {
    weak var view: UITextView?
    var source: ChatReadingText.Source?

    func offset(at point: CGPoint, source: ChatReadingText.Source, viewport: ChatReadingViewport) -> Int? {
        guard self.source == source, let view, let origin = viewport.view,
              let window = view.window, origin.window === window else { return nil }
        var local = view.convert(point, from: origin)
        guard local.y >= view.bounds.minY, local.y < view.bounds.maxY else { return nil }
        local.x = max(local.x, view.bounds.minX + 2)
        let text = view.textStorage.string as NSString
        let guide = local.y + 0.5
        // A hit at the leading edge can return the insertion position from
        // either side of a wrap, even when the point is inside the next line.
        // Compare both sides of that insertion against their rendered rects.
        local.y = min(guide + 1, view.bounds.maxY)
        guard text.length > 0,
              let position = view.characterRange(at: local)?.start ?? view.closestPosition(to: local) else { return nil }
        let hit = min(view.offset(from: view.beginningOfDocument, to: position), text.length - 1)
        let rangeAt: (Int) -> NSRange
        if case .code = source.block {
            rangeAt = { text.lineRange(for: NSRange(location: $0, length: 0)) }
        } else {
            rangeAt = { text.rangeOfComposedCharacterSequence(at: $0) }
        }
        let range = rangeAt(hit)
        var offsets = [range.location]
        if range.upperBound < text.length { offsets.append(range.upperBound) }
        if range.location > 0 { offsets.append(rangeAt(range.location - 1).location) }

        var best: (offset: Int, score: (CGFloat, CGFloat))?
        for offset in offsets {
            guard let rect = characterRect(at: offset, in: view) else { continue }
            let score = (max(rect.minY - guide, guide - rect.maxY, 0), abs(rect.minY - guide))
            if let best, score >= best.score { continue }
            best = (offset, score)
        }
        return best?.offset
    }

    func rect(at offset: Int, source: ChatReadingText.Source, viewport: ChatReadingViewport) -> CGRect? {
        guard self.source == source, let view, let origin = viewport.view,
              let window = view.window, origin.window === window,
              let rect = characterRect(at: offset, in: view) else { return nil }
        return view.convert(rect, to: origin)
    }

    private func characterRect(at offset: Int, in view: UITextView) -> CGRect? {
        guard (0..<view.textStorage.length).contains(offset),
              let start = view.position(from: view.beginningOfDocument, offset: offset) else { return nil }
        let character = (view.textStorage.string as NSString).rangeOfComposedCharacterSequence(at: offset)
        guard character.location == offset,
              let end = view.position(from: start, offset: character.length),
              let range = view.textRange(from: start, to: end) else { return nil }
        let rect = view.selectionRects(for: range).first(where: { !$0.rect.isEmpty })?.rect
            ?? view.caretRect(for: start)
        guard !rect.isNull, !rect.isInfinite, rect.height > 0 else { return nil }
        return rect
    }
}

struct ChatTextView: UIViewRepresentable {
    let lines: [ChatSelectableText.Line]
    let style: ChatSelectableText.Style
    let quotable: Bool
    var isPrompt = false
    var readingLayout: ChatTextReadingLayout? = nil

    /// Everything the attributed text is made from.
    struct Source: Equatable {
        let lines: [ChatSelectableText.Line]
        let style: ChatSelectableText.Style
        let colors: ChatColors
        let fonts: ChatFonts
        let legibilityWeight: LegibilityWeight?
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var source: Source?
        /// The text last given to the view, as built: what the next one is
        /// compared with. The view's own storage may carry attributes the
        /// system added.
        var shown: NSAttributedString?
        /// Counts each new text. A menu offered before a change cannot
        /// quote what replaced it, however alike the two read.
        var revision = 0
        var quotable = false
        var target: ChatQuoteTarget?
        var sourceID: String?
        var actionContext: ChatActionContext?
        var actionTarget: ChatActionTarget?
        /// Measures text that never wraps, kept equal to `shown`.
        var measure: ChatTextMeasure?

        func textView(
            _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            menu(textView, ranges: [range], suggestedActions: suggestedActions)
        }

        @available(iOS 26.0, *)
        func textView(
            _ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            menu(textView, ranges: ranges.map(\.rangeValue), suggestedActions: suggestedActions)
        }

        /// The system's own actions, led by "Ask about this" when the
        /// selection can be quoted. Nil leaves the system menu as it is.
        private func menu(_ textView: UITextView, ranges: [NSRange], suggestedActions: [UIMenuElement]) -> UIMenu? {
            var items: [UIMenuElement] = []
            if let ask = quoteAction(textView, ranges: ranges) { items.append(ask) }
            if let actionContext, let actionTarget {
                let actions = actionContext.router.actions(for: actionTarget)
                if !actions.isEmpty {
                    items.append(UIMenu(title: "Message", children: actions.map { item in
                        UIAction(
                            title: item.title, subtitle: item.control.disabledReason,
                            image: UIImage(systemName: item.symbolName),
                            attributes: item.control.isEnabled ? [] : .disabled
                        ) { [weak self] _ in
                            guard self?.actionTarget == actionTarget else { return }
                            actionContext.router.perform(item.kind, on: actionTarget, scope: actionContext.scope)
                        }
                    }))
                }
            }
            return items.isEmpty ? nil : UIMenu(children: items + suggestedActions)
        }

        func messageAccessibilityActions() -> [UIAccessibilityCustomAction] {
            guard let actionContext, let actionTarget else { return [] }
            return ChatActionRouter.accessibilityActions(in: actionContext.router.actions(for: actionTarget)).map { item in
                UIAccessibilityCustomAction(name: item.title) { [weak self] _ in
                    guard self?.actionTarget == actionTarget else { return false }
                    return actionContext.router.perform(item.kind, on: actionTarget, scope: actionContext.scope) != nil
                }
            }
        }

        private func quoteAction(_ textView: UITextView, ranges: [NSRange]) -> UIAction? {
            // One contiguous range only: a union of several would carry the
            // text between them.
            guard quotable, ranges.count == 1, let range = ranges.first,
                  let target, target.isOffered, let sourceID,
                  target.router.offers(in: target.conversationID)
            else { return nil }
            let router = target.router
            guard let excerpt = ChatQuote.excerpt(of: textView.attributedText.string, utf16Range: range)
            else { return nil }
            let revision = revision
            let conversationID = target.conversationID

            let action = UIAction(
                title: "Ask about this",
                image: UIImage(systemName: "text.quote"),
                identifier: UIAction.Identifier("chat.quote.ask")
            ) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                // The same selection over the same text, in the same
                // conversation: otherwise the reader selects again.
                guard self.revision == revision,
                      Self.selection(of: textView) == [range],
                      ChatQuote.excerpt(of: textView.attributedText.string, utf16Range: range) == excerpt
                else {
                    Self.clearSelection(of: textView)
                    return
                }
                let quote = ChatQuote(conversationID: conversationID, messageID: sourceID, text: excerpt)
                Self.clearSelection(of: textView)
                router.stageIfCurrent(quote)
            }
            action.accessibilityIdentifier = "conversation.quote.ask"
            if let problem = router.quoting.stagingProblem(excerpt) {
                action.attributes = .disabled
                action.subtitle = problem.message
            }
            return action
        }

        private static func selection(of textView: UITextView) -> [NSRange] {
            if #available(iOS 26.0, *) {
                return textView.selectedRanges
            }
            return [textView.selectedRange]
        }

        private static func clearSelection(of textView: UITextView) {
            textView.selectedTextRange = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        // Text that never wraps is code, which can run to thousands of lines
        // and lines thousands of points wide. TextKit 2 keeps a view per line
        // and revisits every one of them on each edit, so a growing fence
        // costs more with every line. TextKit 1 draws in tiles, only where
        // the text is on screen. Prose keeps TextKit 2.
        let view = ProbedTextView(usingTextLayoutManager: style.wraps)
        view.delegate = context.coordinator
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Keep the text view itself focusable so its prompt actions are
        // available to VoiceOver.
        if isPrompt { view.isAccessibilityElement = true }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        readingLayout?.view = view
        readingLayout?.source = context.environment.chatReadingTextSource
        let source = Source(
            lines: lines,
            style: style,
            colors: context.environment.chatColors,
            fonts: context.environment.chatFonts,
            legibilityWeight: context.environment.legibilityWeight
        )
        // Changing the text can drop the reader's selection, so only do it
        // when something it is made from changed.
        let coordinator = context.coordinator
        coordinator.quotable = quotable
        coordinator.target = context.environment.chatQuoteTarget
        coordinator.sourceID = context.environment.chatQuoteSourceID
        coordinator.actionContext = context.environment.chatActionContext
        coordinator.actionTarget = context.environment.chatActionTarget
        let changed = ChatRenderProbe.measure(.compare, size: view.textStorage.length, view: view) {
            coordinator.source != source
        }
        if changed {
            coordinator.source = source
            // A menu offered before any change quotes nothing, however alike
            // the two texts read: the reader selects again.
            coordinator.revision += 1
            let text = ChatRenderProbe.measure(.attributed, size: view.textStorage.length, view: view) {
                Self.attributed(source)
            }
            let unchanged = ChatRenderProbe.measure(.assign, size: text.length, view: view) {
                Self.show(text, in: view, replacing: coordinator.shown)
            }
            if !style.wraps {
                let measure = coordinator.measure ?? ChatTextMeasure()
                coordinator.measure = measure
                // The measured text is the one shown before, so what the
                // view kept, the measure keeps.
                measure.show(text, unchanged: measure.text.length == coordinator.shown?.length ? unchanged : 0)
                Self.matchTrailingLine(of: text, in: view)
            } else {
                coordinator.measure = nil
            }
            coordinator.shown = text
            if isPrompt { view.accessibilityLabel = text.string }
            // Links take the view's tint. Nil inherits the app's own.
            view.tintColor = source.colors.accent == .accentColor ? nil : UIColor(source.colors.accent)
        }
        view.textContainer.lineBreakMode = style.wraps ? .byWordWrapping : .byClipping
    }

    /// Puts `text` in the view. Only what follows the part identical to the
    /// text shown before is replaced, so a selection in that part stays as
    /// it is: a list gaining an item or a fence gaining a line keeps what
    /// the reader selected above. Restyling an identical string edits only
    /// attributes so a font or color change can preserve the selection.
    ///
    /// A selection reaching into what changed is cleared: the system would
    /// otherwise keep its range over different characters.
    ///
    /// Returns the UTF-16 units at the start that were kept.
    @discardableResult
    static func show(_ text: NSAttributedString, in view: UITextView, replacing shown: NSAttributedString?) -> Int {
        let plan = ChatTextEdit.plan(from: view.textStorage.length == shown?.length ? shown : nil, to: text)
        let selection = view.selectedRange
        let storage = view.textStorage
        if plan.unchanged < text.length, let shown, storage.length == shown.length,
           shown.string.utf8.elementsEqual(text.string.utf8) {
            storage.beginEditing()
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
            return plan.unchanged
        }
        if plan.unchanged > 0 {
            let tail = NSRange(location: plan.unchanged, length: storage.length - plan.unchanged)
            if tail.length > 0 || text.length > plan.unchanged {
                storage.beginEditing()
                storage.replaceCharacters(
                    in: tail,
                    with: text.attributedSubstring(from: NSRange(location: plan.unchanged, length: text.length - plan.unchanged))
                )
                storage.endEditing()
            }
        } else {
            view.attributedText = text
        }
        if selection.length > 0, !plan.keeps(selection) {
            view.selectedTextRange = nil
        }
        return plan.unchanged
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        ChatRenderProbe.measure(.sizing, size: uiView.textStorage.length, view: uiView) {
            if !style.wraps, let measure = context.coordinator.measure {
                // The width proposed does not matter: the text never wraps.
                return Self.unwrappedSize(measure.size, available: .greatestFiniteMagnitude)
            }
            return size(proposal, uiView)
        }
    }

    private func size(_ proposal: ProposedViewSize, _ uiView: UITextView) -> CGSize {
        let available = style.wraps ? (proposal.width ?? .greatestFiniteMagnitude) : .greatestFiniteMagnitude
        // `UITextView.sizeThatFits` answers with the width it was offered, so
        // the used width comes from the text and the height from the view.
        let used = uiView.attributedText.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).width
        let width = Self.unwrappedWidth(used, available: available)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }

    /// The size of text that never wraps, from its measured used size: one
    /// point wider than its widest line, as the view draws a line exactly
    /// as wide clipped, and the view's height rounded up to the point.
    static func unwrappedSize(_ used: CGSize, available: CGFloat) -> CGSize {
        CGSize(width: unwrappedWidth(used.width, available: available), height: ceil(used.height))
    }

    /// The width of text that never wraps from its widest line's used width.
    static func unwrappedWidth(_ used: CGFloat, available: CGFloat) -> CGFloat {
        min(available, ceil(used) + 1)
    }

    /// Lays out the empty line after a final line break in the text's own
    /// last style, as `ChatTextMeasure` does. Left alone, TextKit 1 sizes it
    /// with the view's default font, so an open fence would end a little
    /// shorter or taller than measured.
    static func matchTrailingLine(of text: NSAttributedString, in view: UITextView) {
        guard text.length > 0 else { return }
        let attributes = text.attributes(at: text.length - 1, effectiveRange: nil)
        if !(view.typingAttributes as NSDictionary).isEqual(to: attributes) {
            view.typingAttributes = attributes
        }
    }

    /// A plain `UITextView` whose own layout pass the render probe can time.
    private final class ProbedTextView: UITextView {
        override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
            get {
                let messageActions = (delegate as? Coordinator)?.messageAccessibilityActions() ?? []
                let actions = messageActions + (super.accessibilityCustomActions ?? [])
                return actions.isEmpty ? nil : actions
            }
            set { super.accessibilityCustomActions = newValue }
        }

        override func layoutSubviews() {
            ChatRenderProbe.measure(.textLayout, size: textStorage.length, view: self) {
                super.layoutSubviews()
            }
        }
    }

    static func attributed(_ source: Source) -> NSAttributedString {
        let fonts = source.fonts
        let style = source.style
        let newlineFont = fonts.platformFont(style.font)
        let markerAttributes: [NSAttributedString.Key: Any] = [
            .font: fonts.markerFont(style.font.style),
            .foregroundColor: source.colors.secondaryText.map(platformColor) ?? .secondaryLabel,
        ]
        let color: UIColor = switch style.tone {
        case .primary: source.colors.text.map(platformColor) ?? .label
        case .secondary: source.colors.secondaryText.map(platformColor) ?? .secondaryLabel
        case .failure: platformColor(source.colors.failure)
        }

        let result = NSMutableAttributedString()
        for (index, line) in source.lines.enumerated() {
            let start = result.length
            let paragraph = NSMutableParagraphStyle()
            let indent = CGFloat(line.depth) * 16
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent
            if !style.wraps {
                paragraph.lineBreakMode = .byClipping
            }
            if let marker = line.marker {
                // Wrapped lines hang under the item's text, not its marker.
                let column = indent + ceil((marker as NSString).size(withAttributes: markerAttributes).width) + 6
                paragraph.headIndent = column
                paragraph.tabStops = [NSTextTab(textAlignment: .natural, location: column)]
                result.append(NSAttributedString(string: marker + "\t", attributes: markerAttributes))
            }
            // The space between lines leads the later one, so a line that
            // gains a successor keeps every attribute it had.
            if index > 0 {
                paragraph.paragraphSpacingBefore = 4
            }
            result.append(inline(line.text, fonts: fonts, spec: style.font, color: color))
            if index < source.lines.count - 1 {
                result.append(NSAttributedString(string: "\n", attributes: [.font: newlineFont]))
            }
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: start, length: result.length - start))
        }
        return result
    }

    /// One `UIColor` per SwiftUI color, so text built twice from the same
    /// colors compares equal attribute for attribute: converting again may
    /// give a color object that is not.
    private static var platformColors: [Color: UIColor] = [:]

    static func platformColor(_ color: Color) -> UIColor {
        if let known = platformColors[color] { return known }
        let made = UIColor(color)
        if platformColors.count > 64 { platformColors.removeAll() }
        platformColors[color] = made
        return made
    }

    /// Carries the inline Markdown a `Text` would draw: emphasis, code,
    /// strikethrough and links.
    private static func inline(
        _ text: AttributedString, fonts: ChatFonts, spec: ChatFontSpec, color: UIColor
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [
                .font: fonts.platformFont(spec, intent: intent), .foregroundColor: color,
            ]
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link {
                attributes[.link] = link
            }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }
}
#endif
