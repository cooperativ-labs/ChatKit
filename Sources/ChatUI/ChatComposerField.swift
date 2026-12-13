import SwiftUI

/// The composer's text field: one line at rest, growing upward as it fills,
/// then scrolling.
///
/// On iOS it is a `UITextView`, because SwiftUI's `TextField` pastes only
/// strings: a screenshot on the clipboard would never offer Paste at all.
/// Pasted and dropped files go to `onFiles`; text still lands in the field.
struct ChatComposerField: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    var isEditable = true
    /// Off when a file could not be staged. The field then takes text only.
    var acceptsFiles = false
    var onFiles: ([ChatPastedFile]) -> Void = { _ in }

    #if canImport(UIKit)
    var body: some View {
        ChatComposerTextView(
            text: $text, isFocused: $isFocused, placeholder: placeholder,
            isEditable: isEditable, acceptsFiles: acceptsFiles, onFiles: onFiles
        )
        .overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .chatFont(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
    #else
    @FocusState private var hasFocus: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .lineLimit(ChatComposerMetrics.fieldLineLimit)
            .textFieldStyle(.plain)
            .chatFont(.body)
            .disabled(!isEditable)
            .focused($hasFocus)
            .onAppear { hasFocus = isFocused }
            .onChange(of: isFocused) { _, focused in hasFocus = focused }
            .onChange(of: hasFocus) { _, focused in isFocused = focused }
    }
    #endif
}

#if canImport(UIKit)
import UIKit

private struct ChatComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    let isEditable: Bool
    let acceptsFiles: Bool
    let onFiles: ([ChatPastedFile]) -> Void

    func makeUIView(context: Context) -> ChatFileAcceptingTextView {
        let view = ChatFileAcceptingTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        // Insets off so the text sits exactly where the placeholder does.
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        // The font is set for each text size, below.
        view.adjustsFontForContentSizeCategory = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "conversation.composer.field"
        // The built-in text drop only understands text and would claim a drag
        // before ours could see an image, so one interaction handles both.
        if let textDrop = view.textDropInteraction { view.removeInteraction(textDrop) }
        view.addInteraction(UIDropInteraction(delegate: context.coordinator))
        return view
    }

    func updateUIView(_ view: ChatFileAcceptingTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        view.isEditable = isEditable
        view.acceptsFiles = acceptsFiles && isEditable
        view.onFiles = onFiles
        view.accessibilityLabel = placeholder

        let colors = context.environment.chatColors
        let font = context.environment.chatFonts.platformFont(ChatFontSpec())
        let textColor = colors.text.map { UIColor($0) } ?? .label
        if view.font != font { view.font = font }
        if view.textColor != textColor { view.textColor = textColor }
        // Nil inherits the app's own.
        view.tintColor = colors.accent == .accentColor ? nil : UIColor(colors.accent)

        // Replacing the text unchanged would reset the caret, and replacing it
        // mid-composition would commit a half-typed character. Text the field
        // did not write itself still wins: the host app cleared the draft
        // after a send, or put something in it.
        if view.text != text, view.markedTextRange == nil || text != coordinator.reported {
            view.text = text
        }
        coordinator.reported = text

        let wantsFocus = isEditable && isFocused
        view.wantsFocus = wantsFocus
        if wantsFocus != view.isFirstResponder {
            // Deferred: changing the first responder during a SwiftUI update
            // re-enters layout while the keyboard is being presented.
            DispatchQueue.main.async { [weak view] in view?.settleFocus() }
        }
    }

    static func dismantleUIView(_ view: ChatFileAcceptingTextView, coordinator: Coordinator) {
        // Leaving the window ends editing, which must not write state back
        // into a view that is going away.
        view.delegate = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ChatFileAcceptingTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let lineHeight = context.environment.chatFonts.platformFont(ChatFontSpec()).lineHeight
        let lines = context.environment.dynamicTypeSize.isAccessibilitySize
            ? ChatComposerMetrics.largeTextFieldLineLimit : ChatComposerMetrics.fieldLineLimit
        let content = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(
            max(content, lineHeight * CGFloat(lines.lowerBound)),
            lineHeight * CGFloat(lines.upperBound)
        )
        return CGSize(width: width, height: ceil(height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextViewDelegate, UIDropInteractionDelegate {
        var parent: ChatComposerTextView
        /// The draft as this field last wrote or read it.
        var reported: String

        init(parent: ChatComposerTextView) {
            self.parent = parent
            reported = parent.text
        }

        func textViewDidChange(_ textView: UITextView) {
            reported = textView.text
            if parent.text != textView.text { parent.text = textView.text }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            (textView as? ChatFileAcceptingTextView)?.wantsFocus = true
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            (textView as? ChatFileAcceptingTextView)?.wantsFocus = false
            if parent.isFocused { parent.isFocused = false }
        }

        // MARK: Drop

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            guard parent.isEditable else { return false }
            return session.items.contains { item in
                (parent.acceptsFiles && ChatPastedFile(item.itemProvider) != nil)
                    || item.itemProvider.canLoadObject(ofClass: NSString.self)
            }
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: .copy)
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            guard parent.isEditable else { return }
            var files: [ChatPastedFile] = []
            var texts: [NSItemProvider] = []
            for provider in session.items.map(\.itemProvider) {
                if parent.acceptsFiles, let file = ChatPastedFile(provider) {
                    files.append(file)
                } else if provider.canLoadObject(ofClass: NSString.self) {
                    texts.append(provider)
                }
            }
            if !files.isEmpty { parent.onFiles(files) }
            guard !texts.isEmpty, let textView = interaction.view as? UITextView else { return }
            insertText(from: texts, into: textView, at: session.location(in: textView))
        }

        /// Stands in for the text drop the field gave up: dropped text goes
        /// where the finger let go, joined in drag order.
        private func insertText(from providers: [NSItemProvider], into textView: UITextView, at point: CGPoint) {
            Task { @MainActor in
                var strings: [String] = []
                for provider in providers {
                    if let string = await Self.loadString(from: provider) { strings.append(string) }
                }
                let joined = strings.joined(separator: " ")
                guard textView.isEditable, textView.window != nil, !joined.isEmpty else { return }
                let position = textView.closestPosition(to: point) ?? textView.endOfDocument
                if let range = textView.textRange(from: position, to: position) {
                    textView.replace(range, withText: joined)
                }
                textViewDidChange(textView)
            }
        }

        private static func loadString(from provider: NSItemProvider) async -> String? {
            await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    continuation.resume(returning: object as? String)
                }
            }
        }
    }
}

/// `UITextView` whose Paste also accepts images and files.
private final class ChatFileAcceptingTextView: UITextView {
    var acceptsFiles = false
    var onFiles: (([ChatPastedFile]) -> Void)?
    var wantsFocus = false

    func settleFocus() {
        if wantsFocus {
            if window != nil, !isFirstResponder { becomeFirstResponder() }
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }

    /// Focus asked for before the field was on screen is taken here.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, wantsFocus else { return }
        DispatchQueue.main.async { [weak self] in self?.settleFocus() }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Decided from the pasteboard's type list alone; reading its items
        // here would raise the paste-permission prompt just for opening the
        // edit menu.
        if action == #selector(paste(_:)), acceptsFiles, Self.hasFiles(.general) { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard acceptsFiles else { return super.paste(sender) }
        let pasteboard = UIPasteboard.general
        let providers = pasteboard.itemProviders
        let files = providers.compactMap(ChatPastedFile.init)
        guard !files.isEmpty else { return super.paste(sender) }
        onFiles?(files)
        // A mixed clipboard keeps its text: the field pastes the strings and
        // ignores the image items it cannot render.
        if files.count < providers.count, pasteboard.hasStrings { super.paste(sender) }
    }

    private static func hasFiles(_ pasteboard: UIPasteboard) -> Bool {
        if pasteboard.hasImages { return true }
        return pasteboard.types(forItemSet: nil)?.contains { ChatPastedFile.type(for: $0) != nil } ?? false
    }
}
#endif
