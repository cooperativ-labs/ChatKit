@testable import ChatCore
import XCTest

/// Rows keep their identity while a conversation grows: tail following, the
/// reader's place and a text selection all depend on it.
final class ChatStreamingTests: XCTestCase {
    private func snapshot(_ turns: [ChatTurn], paging: ChatPaging = ChatPaging()) -> ChatSnapshot {
        ChatSnapshot(conversationID: "c", phase: .working, turns: turns, paging: paging, input: .composer(ChatComposerState()))
    }

    private func tool(_ id: String, _ status: ChatToolStatus = .succeeded) -> ChatTool {
        ChatTool(id: id, name: "Read", status: status)
    }

    // MARK: - Grouped anchors

    func testAToolRunKeepsItsRowWhileCallsAreAddedToIt() {
        var group = ChatActivityGroup(id: "t1", tools: [tool("t1", .running)])
        var rows: [String?] = []
        for id in ["t1", "t2", "t3"] {
            if id != "t1" { group.tools.append(tool(id, .running)) }
            let turn = ChatTurn(id: "u", entries: [.activity(group)])
            rows.append(snapshot([turn], paging: ChatPaging(tailID: id)).rowID(containing: id))
        }
        XCTAssertEqual(rows, ["t1", "t1", "t1"], "every new tail lands on the group's own row")
        XCTAssertEqual(group.runningTool?.id, "t3")
    }

    func testAnAnchorInsideAnyRowFindsTheRowThatDrawsIt() {
        let deepest = ChatAgentEvent(id: "deepest", content: .reasoning("Why"))
        let inner = ChatAgentEvent(
            id: "inner", content: .subagent(ChatSubagent(name: "B", progress: ChatProgress(.running, label: "Running"))),
            children: [deepest]
        )
        let outer = ChatAgentEvent(
            id: "outer", content: .subagent(ChatSubagent(name: "A", progress: ChatProgress(.running, label: "Running"))),
            children: [ChatAgentEvent(id: "nested-tool", content: .tool(tool("nested-tool"))), inner]
        )
        // The window starts in the middle of an exchange, so the first turn
        // has no prompt; the second turn shares its prompt's identifier.
        let conversation = snapshot([
            ChatTurn(id: "window", entries: [.activity(ChatActivityGroup(id: "t1", tools: [tool("t1"), tool("t2")]))]),
            ChatTurn(id: "u", prompt: ChatMessage(id: "u", role: .user, text: "go"), entries: [
                .event(outer),
                .request(ChatRequest(id: "row", requestID: "req", kind: .question, prompt: "?")),
                .placeholder(ChatPlaceholder(id: "new", text: "Newer")),
            ]),
        ])
        let expected = [
            "t1": "t1", "t2": "t1", "u": "u", "outer": "outer", "nested-tool": "outer",
            "inner": "outer", "deepest": "outer", "row": "row", "new": "new",
        ]
        for (item, row) in expected { XCTAssertEqual(conversation.rowID(containing: item), row, item) }
        XCTAssertNil(conversation.rowID(containing: "window"), "a turn is never a scroll target")
        XCTAssertNil(conversation.rowID(containing: "req"), "a request is found by its row, not by what it is answered under")
    }

    func testAnAnchorTrimmedFromTheWindowMovesNothing() {
        var follow = ChatTailFollowState()
        let conversation = snapshot([], paging: ChatPaging(prependAnchorID: "gone"))
        let row = conversation.paging.prependAnchorID.flatMap(conversation.rowID(containing:))
        XCTAssertEqual(follow.historyPrepended(anchorID: row), .none)
    }

    // MARK: - Streaming edits

    func testAGrowingReplyChangesOnlyItsOwnRow() {
        func turn(_ text: String) -> ChatTurn {
            ChatTurn(id: "u", prompt: ChatMessage(id: "u", role: .user, text: "go"), entries: [
                .activity(ChatActivityGroup(id: "t1", tools: [tool("t1")])),
                .message(ChatMessage(id: "a", role: .assistant, text: text)),
            ], isNewest: true)
        }
        let before = turn("The first"), after = turn("The first half, then the rest")
        XCTAssertEqual(before.entries.map(\.id), after.entries.map(\.id))
        XCTAssertEqual(before.prompt, after.prompt)
        XCTAssertEqual(before.entries[0], after.entries[0], "an equal row is not drawn again")
        XCTAssertNotEqual(before.entries[1], after.entries[1])
    }

    /// Blocks are drawn by position, so a block already finished must stay
    /// where it is while later ones arrive. Otherwise text a reader has
    /// selected is replaced under their finger.
    func testFinishedMarkdownBlocksStayPutWhileAReplyStreams() {
        let parts = [
            "# Result\n\n",
            "The build passes. Run `swift test` **first**.\n\n",
            "- one\n- two\n  - nested\n\n",
            "```swift\nlet a = 1\n\nlet b = 2\n```\n\n",
            "| Name | Result |\n| --- | --- |\n| a | ok |\n\n",
            "> Quoted\n\n",
            "Done.",
        ]
        let source = parts.joined()
        let final = ChatMarkdown.blocks(from: source)
        XCTAssertEqual(final.count, parts.count)

        var ends: [Int] = []
        for part in parts { ends.append((ends.last ?? 0) + part.count) }
        for length in 1...source.count {
            let blocks = ChatMarkdown.blocks(from: String(source.prefix(length)))
            let finished = ends.filter { $0 <= length }.count
            XCTAssertEqual(Array(blocks.prefix(finished)), Array(final.prefix(finished)), "at \(length) characters")
            XCTAssertLessThanOrEqual(blocks.count, finished + 1, "at \(length) characters")
        }
    }

    func testAnUnfinishedCodeBlockIsCodeFromItsFirstLine() {
        XCTAssertEqual(
            ChatMarkdown.blocks(from: "Look:\n```swift\nlet a = **1**"),
            [.paragraph("Look:"), .code(language: "swift", code: "let a = **1**")]
        )
    }

    // MARK: - Tail following over snapshots

    func testAReaderInHistoryIsLeftAloneUntilTheyAskForTheNewestRow() {
        var follow = ChatTailFollowState()
        XCTAssertEqual(follow.itemsAppended(), .scrollToTail(animated: true))
        follow.viewportMoved(distanceFromBottom: 500, isUserDriven: true)
        for _ in 0..<5 {
            XCTAssertEqual(follow.itemsAppended(), .none)
            // The rows that arrived push the end further away.
            follow.viewportMoved(distanceFromBottom: 900, isUserDriven: false)
        }
        XCTAssertEqual(follow.historyPrepended(anchorID: "row"), .restoreAnchor("row"))
        XCTAssertTrue(follow.showsJumpToLatest)
        XCTAssertTrue(follow.hasUnseenItems)
        XCTAssertEqual(follow.jumpToLatest(), .scrollToTail(animated: true))
        XCTAssertFalse(follow.showsJumpToLatest)
        // The scroll is still on its way; that must not release it again.
        follow.viewportMoved(distanceFromBottom: 700, isUserDriven: false)
        XCTAssertEqual(follow.itemsAppended(), .scrollToTail(animated: true))
    }

    func testJumpingFromAnOlderWindowFollowsOnceTheNewestRowsAreBack() {
        var follow = ChatTailFollowState()
        XCTAssertEqual(follow.itemsAppended(tailIsRendered: false), .none)
        _ = follow.jumpToLatest()
        XCTAssertEqual(follow.itemsAppended(tailIsRendered: true), .scrollToTail(animated: true))
    }
}
