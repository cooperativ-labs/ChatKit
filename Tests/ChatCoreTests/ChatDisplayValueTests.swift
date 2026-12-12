@testable import ChatCore
import XCTest

/// The rules that came over from Latch with the display values.
final class ChatDisplayValueTests: XCTestCase {
    private let catalog = [
        ChatCommand(name: "compact", description: "Compact history", source: "builtin"),
        ChatCommand(name: "plugin:review", description: "Review changes", source: "plugin"),
    ]

    func testSlashSuggestionsRequireAdvertisedCatalogAndCommandToken() {
        func names(_ draft: String, catalog: [ChatCommand]? = nil) -> [String] {
            ChatCommandPicker(draft: draft, catalog: catalog ?? self.catalog, canSelect: true).commands.map(\.name)
        }
        XCTAssertEqual(names("/"), ["compact", "plugin:review"])
        XCTAssertEqual(names("/COM"), ["compact"])
        XCTAssertEqual(names("/plugin:"), ["plugin:review"])
        XCTAssertEqual(names("/unknown"), [])
        XCTAssertEqual(names("/", catalog: []), [], "Never invent commands when no catalog is advertised")
        for draft in ["", "hello /", " /compact", "/compact ", "/compact args", "/compact\n"] {
            XCTAssertEqual(names(draft), [], draft)
        }
    }

    func testPickingOnlyInsertsAnAvailableCommandAndLeavesArgumentsReady() {
        let picker = ChatCommandPicker(draft: "/com", catalog: catalog, canSelect: true)
        XCTAssertEqual(picker.inserting(catalog[0]), "/compact ")
        XCTAssertNil(picker.inserting(catalog[1]), "A stale filtered-out row cannot insert")
        let busy = ChatCommandPicker(draft: "/", catalog: catalog, canSelect: false)
        XCTAssertEqual(busy.commands, catalog, "Busy suggestions remain visible but disabled")
        XCTAssertNil(busy.inserting(catalog[0]))
        let gone = ChatCommandPicker(draft: "/", catalog: [], canSelect: true)
        XCTAssertNil(gone.inserting(catalog[0]), "A withdrawn catalog removes its actions")
    }

    func testFocusFollowsWhoseTurnIsNewest() {
        func focuses(_ turns: [ChatTurn], mode: ChatSubmitControl.Mode = .send) -> Bool {
            let composer = ChatComposerState(submit: ChatSubmitControl(mode: mode))
            return ChatSnapshot(conversationID: "c", phase: .idle, turns: turns, input: .composer(composer)).shouldFocusOnOpen
        }
        let user = ChatMessage(id: "u1", role: .user, text: "hi")
        let agent = ChatMessage(id: "a1", role: .assistant, text: "hi")
        func turn(_ entries: [ChatEntry]) -> [ChatTurn] { [ChatTurn(id: "u1", prompt: user, entries: entries, isNewest: true)] }

        XCTAssertTrue(focuses([]))
        XCTAssertFalse(focuses([], mode: .queueOnDevice))
        XCTAssertTrue(focuses(turn([])))
        XCTAssertFalse(focuses(turn([]), mode: .queueOnDevice))
        XCTAssertFalse(focuses(turn([.message(agent)])))
        XCTAssertFalse(focuses(turn([.placeholder(ChatPlaceholder(id: "x", text: "Newer"))])))
    }

    func testActivitySummaryNamesTheLiveCallThenCounts() {
        func summary(_ statuses: [ChatToolStatus]) -> String {
            ChatActivityGroup(id: "t0", tools: statuses.enumerated().map {
                ChatTool(id: "t\($0.offset)", name: "Bash", status: $0.element)
            }).summary
        }
        XCTAssertEqual(summary([.succeeded, .running]), "Running Bash")
        XCTAssertEqual(summary([.succeeded]), "Ran 1 tool")
        XCTAssertEqual(summary([.succeeded, .failed]), "Ran 2 tools, 1 failed")
        XCTAssertEqual(summary([.succeeded, .other("future"), .succeeded]), "Ran 3 tools")
    }

    func testRowContainingAnItemDrawnInsideAnotherRow() {
        let tools = ["t1", "t2"].map { ChatTool(id: $0, name: "Read", status: .succeeded) }
        let tasks = ChatAgentEvent(id: "tasks", content: .checklist(ChatChecklist(title: "Tasks", steps: [])))
        let agent = ChatAgentEvent(
            id: "agent",
            content: .subagent(ChatSubagent(name: "", progress: ChatProgress(.running, label: "Running"))),
            children: [tasks]
        )
        let snapshot = ChatSnapshot(conversationID: "c", phase: .working, turns: [ChatTurn(
            id: "u1",
            prompt: ChatMessage(id: "u1", role: .user, text: "go"),
            entries: [.activity(ChatActivityGroup(id: "t1", tools: tools)), .event(agent)]
        )], input: .composer(ChatComposerState()))
        XCTAssertEqual(snapshot.rowID(containing: "u1"), "u1")
        XCTAssertEqual(snapshot.rowID(containing: "t2"), "t1")
        XCTAssertEqual(snapshot.rowID(containing: "tasks"), "agent")
        XCTAssertNil(snapshot.rowID(containing: "missing"))
    }

    func testQuestionDraftSupportsMultiSelectionAndExclusiveFreeText() {
        let red = ChatQuestion.Option(label: "Red"), blue = ChatQuestion.Option(label: "Blue")
        let multi = ChatQuestion(id: "colors", text: "Colors?", options: [red, blue], allowsMultiple: true)
        let single = ChatQuestion(id: "why", text: "Why?", options: [red, blue])
        var draft = ChatQuestionDraft()
        func answer(_ question: ChatQuestion) -> String? { draft.answers(for: [question]).first?.text }
        draft.toggle(blue, for: multi)
        draft.toggle(red, for: multi)
        draft.setText("  Chartreuse  ", for: multi)
        XCTAssertEqual(answer(multi), "Red, Blue, Chartreuse")
        draft.toggle(red, for: multi)
        XCTAssertEqual(answer(multi), "Blue, Chartreuse")
        draft.toggle(red, for: single)
        draft.toggle(blue, for: single)
        XCTAssertEqual(answer(single), "Blue")
        draft.setText("Custom answer", for: single)
        XCTAssertEqual(answer(single), "Custom answer")
        draft.toggle(red, for: single)
        XCTAssertEqual(answer(single), "Red")
        XCTAssertEqual(answer(multi), "Blue, Chartreuse", "each question retains independent edits")
    }
}
