#if canImport(UIKit)
import UIKit

/// Measures text that never wraps, such as a code block, the way the
/// TextKit 1 `UITextView` that draws it lays it out, at the cost of what
/// changed.
///
/// `UITextView.sizeThatFits` lays the whole text out again on every call,
/// even when nothing changed: hundreds of milliseconds for a long fence,
/// several times per update. This keeps its own layout of the same
/// attributed text, with the same engine, in a container too wide to clip
/// anything, and is given the same edits as the text view. Only what an edit
/// touched is laid out again, so a fence gaining a few lines is measured in
/// milliseconds.
///
/// The used width is the widest line, as `boundingRect` gives it. The height
/// is the view's own, before it rounds up to the pixel.
final class ChatTextMeasure {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container: NSTextContainer
    private var measured: CGSize?

    init() {
        // Wide enough for any line a code block holds, and finite.
        container = NSTextContainer(size: CGSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byClipping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    /// The text measured.
    var text: NSAttributedString { storage }

    /// Makes the measured text `text`, keeping its first `unchanged` UTF-16
    /// units, which must be identical, characters and attributes, in both.
    func show(_ text: NSAttributedString, unchanged: Int) {
        let kept = min(unchanged, storage.length, text.length)
        storage.beginEditing()
        if kept == 0 {
            storage.setAttributedString(text)
        } else {
            storage.replaceCharacters(
                in: NSRange(location: kept, length: storage.length - kept),
                with: text.attributedSubstring(from: NSRange(location: kept, length: text.length - kept))
            )
        }
        storage.endEditing()
        measured = nil
    }

    /// The text's used width and height, laid out where it changed since
    /// last asked.
    var size: CGSize {
        if let measured { return measured }
        layout.ensureLayout(for: container)
        let size = layout.usedRect(for: container).size
        measured = size
        return size
    }
}
#endif
