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
/// on. Every other text view keeps the system menu alone.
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

    init(_ text: AttributedString, style: Style = Style(), quotable: Bool = false) {
        self.init(lines: [Line(text: text)], style: style, quotable: quotable)
    }

    init(lines: [Line], style: Style = Style(), quotable: Bool = false) {
        self.lines = lines
        self.style = style
        self.quotable = quotable
    }

    #if canImport(UIKit)
    var body: some View { ChatTextView(lines: lines, style: style, quotable: quotable) }
    #else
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

private struct ChatTextView: UIViewRepresentable {
    let lines: [ChatSelectableText.Line]
    let style: ChatSelectableText.Style
    let quotable: Bool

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
        /// Counts each new text. A menu offered before a change cannot
        /// quote what replaced it, however alike the two read.
        var revision = 0
        var quotable = false
        var target: ChatQuoteTarget?
        var sourceID: String?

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
            return UIMenu(children: [action] + suggestedActions)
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
        let view = UITextView()
        view.delegate = context.coordinator
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let source = Source(
            lines: lines,
            style: style,
            colors: context.environment.chatColors,
            fonts: context.environment.chatFonts,
            legibilityWeight: context.environment.legibilityWeight
        )
        // Reassigning the text drops the reader's selection, so only do it
        // when something it is made from changed.
        let coordinator = context.coordinator
        coordinator.quotable = quotable
        coordinator.target = context.environment.chatQuoteTarget
        coordinator.sourceID = context.environment.chatQuoteSourceID
        if coordinator.source != source {
            coordinator.source = source
            coordinator.revision += 1
            view.attributedText = Self.attributed(source)
            // The system may keep a selection's range over the new text and
            // offer its menu again. What was selected is gone, so the reader
            // selects again rather than quoting what replaced it.
            if quotable, view.selectedRange.length > 0 {
                view.selectedTextRange = nil
            }
            // Links take the view's tint. Nil inherits the app's own.
            view.tintColor = source.colors.accent == .accentColor ? nil : UIColor(source.colors.accent)
        }
        view.textContainer.lineBreakMode = style.wraps ? .byWordWrapping : .byClipping
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let available = style.wraps ? (proposal.width ?? .greatestFiniteMagnitude) : .greatestFiniteMagnitude
        // `UITextView.sizeThatFits` answers with the width it was offered, so
        // the used width comes from the text and the height from the view.
        let used = uiView.attributedText.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).width
        let width = min(available, ceil(used) + 1)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }

    private static func attributed(_ source: Source) -> NSAttributedString {
        let fonts = source.fonts
        let style = source.style
        let newlineFont = fonts.platformFont(style.font)
        let markerAttributes: [NSAttributedString.Key: Any] = [
            .font: fonts.markerFont(style.font.style),
            .foregroundColor: source.colors.secondaryText.map { UIColor($0) } ?? .secondaryLabel,
        ]
        let color: UIColor = switch style.tone {
        case .primary: source.colors.text.map { UIColor($0) } ?? .label
        case .secondary: source.colors.secondaryText.map { UIColor($0) } ?? .secondaryLabel
        case .failure: UIColor(source.colors.failure)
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
            result.append(inline(line.text, fonts: fonts, spec: style.font, color: color))
            if index < source.lines.count - 1 {
                paragraph.paragraphSpacing = 4
                result.append(NSAttributedString(string: "\n", attributes: [.font: newlineFont]))
            }
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: start, length: result.length - start))
        }
        return result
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
