#if canImport(UIKit)
import ChatCore
import SwiftUI
import UIKit
import XCTest
@testable import ChatUI

/// A selectable text view changed in place: what the reader selected stays
/// selected while text after it changes, and is cleared once it changes.
final class ChatTextViewTests: XCTestCase {
    private func source(
        _ lines: [ChatSelectableText.Line],
        colors: ChatColors = ChatColors(),
        size: DynamicTypeSize = .large,
        typography: ChatTypography = .system,
        legibility: LegibilityWeight? = nil
    ) -> ChatTextView.Source {
        ChatTextView.Source(
            lines: lines,
            style: .init(),
            colors: colors,
            fonts: ChatFonts(typography: typography, dynamicTypeSize: size),
            legibilityWeight: legibility
        )
    }

    private func items(_ texts: [String]) -> [ChatSelectableText.Line] {
        texts.enumerated().map { .init(marker: "\($0.offset + 1).", text: ChatMarkdown.inline($0.element)) }
    }

    private func view() -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        return view
    }

    // MARK: Building

    func testAListThatGainsAnItemKeepsEveryAttributeItHad() {
        let one = ChatTextView.attributed(source(items(["first **one**"])))
        let two = ChatTextView.attributed(source(items(["first **one**", "second"])))
        let three = ChatTextView.attributed(source(items(["first **one**", "second\ncontinuation", "third"])))
        XCTAssertEqual(ChatTextEdit.commonPrefix(one, two), one.length)
        XCTAssertEqual(ChatTextEdit.commonPrefix(two, three), two.length)
        // Lines after the first are spaced from the one before.
        let style = three.attribute(.paragraphStyle, at: three.length - 1, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.paragraphSpacingBefore, 4)
        XCTAssertEqual((one.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore, 0)
    }

    func testTheSameSourceBuildsEqualTextWithAHostsOwnColors() {
        let colors = ChatColors(text: Color(red: 0.2, green: 0.3, blue: 0.4), secondaryText: .purple)
        let lines = items(["first", "second"])
        let a = ChatTextView.attributed(source(lines, colors: colors))
        let b = ChatTextView.attributed(source(lines, colors: colors))
        XCTAssertEqual(ChatTextEdit.commonPrefix(a, b), a.length)
    }

    func testSpacingBetweenListLinesIsTheSameHeightAsBefore() {
        // The space that followed each line now leads the next one: the
        // list lays out to the same height.
        let lines = items(["first item that is long enough to wrap onto a second line here", "second", "third"])
        let built = ChatTextView.attributed(source(lines))
        let before = NSMutableAttributedString(attributedString: built)
        var location = 0
        for index in lines.indices {
            let range = (before.string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
            let style = (before.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as! NSParagraphStyle)
                .mutableCopy() as! NSMutableParagraphStyle
            style.paragraphSpacingBefore = 0
            style.paragraphSpacing = index < lines.count - 1 ? 4 : 0
            before.addAttribute(.paragraphStyle, value: style, range: range)
            location = NSMaxRange(range)
        }
        let width: CGFloat = 220
        func height(_ text: NSAttributedString) -> CGFloat {
            let view = view()
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.isScrollEnabled = false
            view.attributedText = text
            return view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        XCTAssertEqual(height(built), height(before), accuracy: 0.5)
        XCTAssertGreaterThan(height(built), height(ChatTextView.attributed(source(Array(lines.prefix(2))))))
    }

    // MARK: Showing

    func testASelectionAboveWhatChangedStaysAndTheTextIsTheNewText() {
        let view = view()
        let first = ChatTextView.attributed(source(items(["Keep the original file", "sec"])))
        ChatTextView.show(first, in: view, replacing: nil)
        let range = (view.text as NSString).range(of: "original file")
        view.selectedRange = range
        let second = ChatTextView.attributed(source(items(["Keep the original file", "second\ncontinuation", "third"])))
        ChatTextView.show(second, in: view, replacing: first)
        XCTAssertEqual(view.selectedRange, range)
        XCTAssertEqual((view.text as NSString).substring(with: view.selectedRange), "original file")
        XCTAssertTrue(view.attributedText.isEqual(to: second) || view.attributedText.string == second.string)
        XCTAssertEqual(view.attributedText.string, second.string)
    }

    func testASelectionOverWhatChangedIsClearedNotMoved() {
        let view = view()
        let first = ChatTextView.attributed(source(items(["Keep the original file", "second"])))
        ChatTextView.show(first, in: view, replacing: nil)
        view.selectedRange = (view.text as NSString).range(of: "original file")
        let edited = ChatTextView.attributed(source(items(["Keep the revised file", "second"])))
        ChatTextView.show(edited, in: view, replacing: first)
        XCTAssertEqual(view.selectedRange.length, 0)
        XCTAssertEqual(view.attributedText.string, edited.string)

        // An edit before the selection would shift it onto other words.
        ChatTextView.show(first, in: view, replacing: edited)
        view.selectedRange = (view.text as NSString).range(of: "second")
        let shifted = ChatTextView.attributed(source(items(["Please keep the original file", "second"])))
        ChatTextView.show(shifted, in: view, replacing: first)
        XCTAssertEqual(view.selectedRange.length, 0)
    }

    func testRestylingKeepsTheSelectedCharacters() {
        let view = view()
        let string = "Keep the original file"
        let first = NSAttributedString(string: string, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        let larger = NSAttributedString(string: string, attributes: [.font: UIFont.systemFont(ofSize: 30)])
        ChatTextView.show(first, in: view, replacing: nil)
        let range = (string as NSString).range(of: "original")
        view.selectedRange = range
        ChatTextView.show(larger, in: view, replacing: first)
        XCTAssertEqual(view.selectedRange, range)
        XCTAssertEqual((view.attributedText.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)?.pointSize, 30)
    }

    func testAGrowingFenceKeepsASelectionInItsFirstLines() {
        let view = view()
        let code: (String) -> NSAttributedString = {
            ChatTextView.attributed(ChatTextView.Source(
                lines: [.init(text: AttributedString($0))],
                style: .init(font: .init(style: .footnote, role: .monospace), wraps: false),
                colors: ChatColors(), fonts: ChatFonts(typography: .system, dynamicTypeSize: .large), legibilityWeight: nil
            ))
        }
        var shown = code("let a = 1\n")
        ChatTextView.show(shown, in: view, replacing: nil)
        let range = NSRange(location: 4, length: 1)
        view.selectedRange = range
        for line in 2...200 {
            let next = code((1...line).map { "let v\($0) = \($0)" }.joined(separator: "\n").replacingOccurrences(of: "let v1 = 1", with: "let a = 1"))
            ChatTextView.show(next, in: view, replacing: shown)
            shown = next
            XCTAssertEqual(view.selectedRange, range, "line \(line)")
        }
        XCTAssertEqual(view.attributedText.string, shown.string)
    }

    func testTypographyAndTextSizeReplaceEverything() {
        let lines = items(["Keep the original file", "second"])
        let base = ChatTextView.attributed(source(lines))
        let larger = ChatTextView.attributed(source(lines, size: .accessibility3))
        XCTAssertEqual(ChatTextEdit.commonPrefix(base, larger), 0, "every run changes size")
        let view = view()
        ChatTextView.show(base, in: view, replacing: nil)
        view.selectedRange = (view.text as NSString).range(of: "original")
        ChatTextView.show(larger, in: view, replacing: base)
        let font = view.attributedText.attribute(.font, at: 5, effectiveRange: nil) as? UIFont
        XCTAssertEqual(font?.pointSize, (larger.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)?.pointSize)
        XCTAssertNotEqual(font?.pointSize, (base.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)?.pointSize)

        let colored = ChatTextView.attributed(source(lines, colors: ChatColors(text: .orange)))
        XCTAssertEqual(ChatTextEdit.commonPrefix(base, colored), "1.\t".utf16.count, "a new text color replaces all but the marker, whose color is the same")
        let face = ChatTypography(body: .init(regular: "Courier"))
        let faced = ChatTextView.attributed(source(lines, typography: face))
        XCTAssertLessThan(ChatTextEdit.commonPrefix(base, faced), 3, "so does a host's own face")
    }

    func testAnIdenticalSourceForALegibilityChangeStillRebuildsTheText() {
        // Legibility is part of the source: a change runs the update, and
        // the text is rebuilt with whatever fonts the system now gives.
        let lines = items(["one"])
        XCTAssertNotEqual(source(lines), source(lines, legibility: .bold))
    }
}
#endif
