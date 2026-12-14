import Foundation
import XCTest
@testable import ChatUI

/// Only what follows the unchanged part of a text view's text is replaced,
/// and a selection survives only over characters that did not change.
final class ChatTextEditTests: XCTestCase {
    private func text(_ string: String, _ attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: string, attributes: attributes)
    }

    func testAnAppendLeavesTheWholeOldTextUnchanged() {
        let plan = ChatTextEdit.plan(from: text("Keep the original file"), to: text("Keep the original file until"))
        XCTAssertEqual(plan.unchanged, 22)
        XCTAssertTrue(plan.keeps(NSRange(location: 9, length: 13)), "\"original file\"")
    }

    func testAnEditStopsTheUnchangedPartWhereItBegins() {
        let plan = ChatTextEdit.plan(from: text("Keep the original file."), to: text("Keep the revised file."))
        XCTAssertEqual(plan.unchanged, 9)
        XCTAssertFalse(plan.keeps(NSRange(location: 9, length: 13)), "the selected words changed")
        XCTAssertTrue(plan.keeps(NSRange(location: 0, length: 4)))
        XCTAssertFalse(ChatTextEdit.plan(from: nil, to: text("a")).keeps(NSRange(location: 0, length: 1)))
    }

    func testATruncationEndsTheUnchangedPartAtTheNewEnd() {
        let plan = ChatTextEdit.plan(from: text("one two three"), to: text("one tw"))
        XCTAssertEqual(plan.unchanged, 6)
        XCTAssertTrue(plan.keeps(NSRange(location: 0, length: 3)))
        XCTAssertFalse(plan.keeps(NSRange(location: 4, length: 3)))
    }

    func testAChangedAttributeIsAChange() {
        let old = NSMutableAttributedString(string: "plain bold")
        let new = NSMutableAttributedString(string: "plain bold")
        new.addAttribute(.link, value: URL(string: "https://example.org")!, range: NSRange(location: 6, length: 4))
        XCTAssertEqual(ChatTextEdit.commonPrefix(old, new), 6)
        XCTAssertEqual(ChatTextEdit.commonPrefix(new, new), 10)
    }

    func testTheUnchangedPartNeverEndsInsideACharacter() {
        // A combining mark or the second half of a pair changes the
        // character before it.
        XCTAssertEqual(ChatTextEdit.plan(from: text("Cafe"), to: text("Cafe\u{301}")).unchanged, 3)
        XCTAssertEqual(ChatTextEdit.plan(from: text("Go \u{1F44D}"), to: text("Go \u{1F44D}\u{1F3FD}")).unchanged, 3)
        XCTAssertEqual(ChatTextEdit.plan(from: text("\u{1F1E8}"), to: text("\u{1F1E8}\u{1F1E6}")).unchanged, 0)
        XCTAssertEqual(ChatTextEdit.plan(from: text("x\u{1F600}"), to: text("x\u{1F601}")).unchanged, 1, "differs in the low surrogate")
    }

    func testLongTextsAreComparedAcrossChunks() {
        let long = String(repeating: "\tlet x = 1\n", count: 4000)
        XCTAssertEqual(ChatTextEdit.commonCharacters(long as NSString, (long + "y") as NSString), (long as NSString).length)
        var changed = Array(long.utf16)
        changed[10_000] = UInt16(UInt8(ascii: "Z"))
        XCTAssertEqual(ChatTextEdit.commonCharacters(long as NSString, String(utf16CodeUnits: changed, count: changed.count) as NSString), 10_000)
    }
}
