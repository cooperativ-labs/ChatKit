import ChatCore
@testable import ChatUI
import XCTest

final class ChatActivityInspectionTests: XCTestCase {
    func testPrependedAndWindowedRunsFollowTheOriginalMember() {
        let inspection = ChatActivityInspection()
        inspection.open(run("b", "c"), mode: .all)
        XCTAssertEqual(inspection.choice(in: run("a", "b", "c"))?.anchor, .tool("b"))
        XCTAssertNil(inspection.choice(in: run("c", "d")))
        XCTAssertEqual(inspection.choice(in: run("b", "c"))?.mode, .all)
        XCTAssertNil(ChatActivityInspection().choice(in: run("b", "c")), "a new transcript has its own choices")
    }

    func testFailureSelectionFollowsOnlyItsSplitFragmentAndSurvivesCorrection() {
        let inspection = ChatActivityInspection()
        inspection.open(run("first", "failed", "last"), mode: .failures, focusing: "failed")
        XCTAssertNil(inspection.choice(in: run("first")))
        XCTAssertEqual(inspection.choice(in: run("failed", "last"))?.mode, .failures)
        // The helper now returns succeeded tools with the same IDs.
        inspection.open(run("failed", "last"), mode: .all)
        XCTAssertEqual(inspection.choice(in: run("failed", "last"))?.anchor, .tool("failed"))
        XCTAssertEqual(inspection.choice(in: run("failed", "last"))?.mode, .all)
    }

    func testMergePrefersFocusThenRecencyAndCollapseClearsBothChoices() {
        let inspection = ChatActivityInspection()
        let first = run("a", "b"), second = run("c", "d")
        let joined = run("a", "b", "c", "d")
        inspection.open(first, mode: .failures, focusing: "b")
        inspection.open(second, mode: .all)
        XCTAssertEqual(inspection.choice(in: joined)?.anchor, .tool("c"))
        inspection.focus(.tool("b"), isFocused: true)
        XCTAssertEqual(inspection.choice(in: joined)?.anchor, .tool("b"))
        inspection.close(joined)
        XCTAssertNil(inspection.choice(in: first))
        XCTAssertNil(inspection.choice(in: second))
    }

    func testAgentChoicesStaySeparateFromRunsAndWindowCacheIsBounded() {
        let inspection = ChatActivityInspection(capacity: 2)
        inspection.open(.agent("a"), mode: .failures)
        inspection.open(run("a"), mode: .all)
        XCTAssertEqual(inspection.choice(in: .agent("a"))?.mode, .failures)
        inspection.open(.agent("b"), mode: .all)
        XCTAssertNil(inspection.choice(in: .agent("a")))
        XCTAssertEqual(inspection.choice(in: run("a"))?.mode, .all)
    }

    func testDetailPageAndFocusedToolFollowTheMemberAcrossRegrouping() {
        let inspection = ChatActivityInspection()
        let group = run("a", "b", "c")
        inspection.open(group, mode: .all)
        XCTAssertEqual(inspection.choice(in: group)?.visibleLimit, 32)
        inspection.showMore(in: group)
        inspection.focusTool("c", in: group, isFocused: true)
        XCTAssertNil(inspection.choice(in: run("a", "b")))
        XCTAssertEqual(inspection.choice(in: run("c", "d"))?.visibleLimit, 64)
        inspection.close(run("c", "d"))
        inspection.open(group, mode: .all)
        XCTAssertEqual(inspection.choice(in: group)?.visibleLimit, 32)
    }

    private func run(_ ids: String...) -> ChatActivityInspection.Scope {
        .run(ChatActivityGroup(id: ids[0], tools: ids.map {
            ChatTool(id: $0, name: "Read", status: .succeeded)
        }))
    }
}
