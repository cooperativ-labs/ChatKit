#if canImport(UIKit)
import ChatCore
import ChatReplay
import SwiftUI
import UIKit
import XCTest
@testable import ChatUI

/// Code measured incrementally is the size the text view itself gives it,
/// however it got there: grown, edited, truncated or replaced.
@MainActor
final class ChatTextMeasureTests: XCTestCase {
    private let style = ChatSelectableText.Style(font: .init(style: .footnote, role: .monospace), wraps: false)

    private func attributed(_ code: String, size: DynamicTypeSize = .large) -> NSAttributedString {
        ChatTextView.attributed(.init(
            lines: [.init(text: AttributedString(code))],
            style: style,
            colors: ChatColors(),
            fonts: ChatFonts(typography: .system, dynamicTypeSize: size),
            legibilityWeight: nil
        ))
    }

    /// What `ChatTextView` answered before it measured incrementally: the
    /// width from `boundingRect`, the height from the view that draws code,
    /// a TextKit 1 one.
    private func reference(_ text: NSAttributedString) -> CGSize {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byClipping
        view.attributedText = text
        ChatTextView.matchTrailingLine(of: text, in: view)
        let used = text.boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).width
        let width = ceil(used) + 1
        let height = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }

    private func answer(_ measure: ChatTextMeasure) -> CGSize {
        ChatTextView.unwrappedSize(measure.size, available: .greatestFiniteMagnitude)
    }

    private static let samples = [
        "", "a", "a\n", "a\nb", "a\n\n", "\n", "\n\n\n", "x\n\n\ny",
        "\tlet x = 1\n\tlet y = 2",
        "emoji 🚀👩‍👩‍👧‍👦 🇨🇦\nnext",
        "日本語のテキスト\nمرحبا بالعالم\nnext",
        "Z\u{335}\u{30d}a\u{336}\u{344}l\u{337}\u{311}g and Cafe\u{301}",
        "ascii\n🚀 fallback line\nascii again\n",
        "\u{08F0}ऄ਼ำก็็็็\n𝔘𝔫𝔦𝔠𝔬𝔡𝔢 ﷽",
        String(repeating: "x", count: 9000),
        String(repeating: "\tline of code  \n", count: 300),
    ]

    func testEachSampleMeasuresAsTheViewDoes() {
        for sample in Self.samples {
            let text = attributed(sample)
            let measure = ChatTextMeasure()
            measure.show(text, unchanged: 0)
            XCTAssertEqual(answer(measure), reference(text), sample.debugDescription)
        }
    }

    /// The fence growing by appends, as a stream sends it, then corrected,
    /// truncated and replaced.
    func testGrowingEditedAndReplacedCodeMeasuresAsTheViewDoes() {
        let code = String(ChatReplayFixtures.fenceCode().prefix(40_000))
            + "\n// 🚀 日本語 مرحبا\n" + String(repeating: "y", count: 3000) + "\n\tend\n"
        let measure = ChatTextMeasure()
        var shown: NSAttributedString?
        func show(_ next: String) {
            let text = attributed(next)
            let unchanged = shown.map { ChatTextEdit.commonPrefix($0, text) } ?? 0
            measure.show(text, unchanged: unchanged)
            shown = text
            XCTAssertEqual(measure.text.string, text.string)
            XCTAssertEqual(answer(measure), reference(text), "\(next.utf8.count) bytes")
        }
        var end = code.startIndex
        while end < code.endIndex {
            end = code.index(end, offsetBy: 1_700, limitedBy: code.endIndex) ?? code.endIndex
            show(String(code[..<end]))
        }
        // An equal-length rewrite in the first line, a truncation that drops
        // the long line, the same text again and an unrelated replacement.
        show("\tXXX" + code.dropFirst(4))
        show(String(code.prefix(10_000)))
        show(String(code.prefix(10_000)))
        show("short\n")
        show("")
        show("after empty")
    }

    func testTypographyChangesMeasureAsTheViewDoes() {
        let code = "\tlet value = 1\n// 🚀 comment\n"
        let measure = ChatTextMeasure()
        for size in [DynamicTypeSize.xSmall, .large, .accessibility5, .large] {
            let text = attributed(code, size: size)
            // Every attribute changed: nothing is kept.
            measure.show(text, unchanged: ChatTextEdit.commonPrefix(measure.text, text))
            XCTAssertEqual(answer(measure), reference(text), "\(size)")
        }
    }

    func testAskingAgainMeasuresNothingNew() {
        let measure = ChatTextMeasure()
        measure.show(attributed(ChatReplayFixtures.fenceCode()), unchanged: 0)
        let first = measure.size
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<100 { XCTAssertEqual(measure.size, first) }
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 50_000_000)
    }

    func testAWidthOfferedIsNeverExceeded() {
        let measured = CGSize(width: 500.2, height: 31.03)
        XCTAssertEqual(ChatTextView.unwrappedSize(measured, available: 200), CGSize(width: 200, height: 32))
        XCTAssertEqual(ChatTextView.unwrappedSize(measured, available: .greatestFiniteMagnitude), CGSize(width: 502, height: 32))
    }
}
#endif
