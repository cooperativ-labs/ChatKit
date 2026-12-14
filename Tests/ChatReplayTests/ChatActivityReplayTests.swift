import ChatCore
import ChatReplay
import XCTest

final class ChatActivityReplayTests: XCTestCase {
    func testTallyAndFailureOrderAcrossTheReplay() {
        for state in ChatReplayFixtures.progressiveActivity {
            let leaves = state.tools.map(event)
            let tally = ChatActivityTally(events: leaves)
            XCTAssertEqual(tally.total, state.expected.total, state.name)
            XCTAssertEqual(tally.running, state.expected.running, state.name)
            XCTAssertEqual(tally.succeeded, state.expected.succeeded, state.name)
            XCTAssertEqual(tally.failed, state.expected.failed, state.name)
            XCTAssertEqual(tally.other, state.expected.other + state.expected.cancelled, state.name)
            XCTAssertEqual(ChatActivityTally.failures(in: leaves).map(\.id), state.expected.failedIDs, state.name)
        }
    }

    func testProjectedAgentScopesAndOrderedNestedFailurePaths() throws {
        let mixed = try XCTUnwrap(ChatReplayFixtures.progressiveActivity.first {
            $0.name == "mixed-failure-and-request"
        })
        let research = mixed.tools.filter { $0.agent == "Research" }.map(event)
        let verify = mixed.tools.filter { $0.agent == "Verify" }.map(event)
        let subagent = ChatSubagent(name: "Search worker", progress: ChatProgress(.succeeded, label: "Completed"))
        let worker = ChatAgentEvent(id: "worker", content: .subagent(subagent), children: research)
        let request = ChatAgentEvent(id: "marker", content: .request(ChatNestedRequest(prompt: "Continue?", outcome: "Pending")))
        let scope = [request, worker] + verify
        let tally = ChatActivityTally(events: scope)
        XCTAssertEqual(tally.labels(loaded: false), ["3 operations", "1 running", "1 failed"])
        XCTAssertEqual(tally.labels(loaded: true), ["3 loaded operations", "1 running", "1 failed"])
        let failures = ChatActivityTally.failures(in: scope)
        XCTAssertEqual(failures.map(\.id), mixed.expected.failedIDs)
        XCTAssertEqual(failures.map(\.agentPath), [["Search worker"]])
        XCTAssertEqual(ChatActivityTally(events: verify).labels(loaded: false), ["1 completed"])
        XCTAssertTrue(ChatActivityTally(events: [request]).labels(loaded: false).isEmpty)

        let secondFailure = ChatAgentEvent(id: "second-row", content: .tool(
            ChatTool(id: "second-call", name: "Read", status: .failed)
        ))
        XCTAssertEqual(ChatActivityTally.failures(in: scope + [secondFailure]).map(\.id), ["research-1", "second-row"])
        let parent = ChatAgentEvent(id: "parent", content: .subagent(subagent), children: scope + [secondFailure])
        let snapshot = ChatSnapshot(conversationID: "test", phase: .working, turns: [
            ChatTurn(id: "turn", entries: [.event(parent)]),
        ], input: .composer(ChatComposerState()))
        XCTAssertEqual(snapshot.rowID(containing: "second-call"), "parent")
        XCTAssertNil(snapshot.rowID(containing: "outside"))
    }

    func testSettledLabelsPromiseOnlyConfirmedOutcomes() {
        let successes = (1...11).map { ChatTool(id: "ok-\($0)", name: "Read", status: .succeeded) }
        let failed = ChatTool(id: "failed", name: "Search", status: .failed)
        let unknown = ChatTool(id: "unknown", name: "Search", status: .other("paused_by_host"))
        XCTAssertEqual(ChatActivityTally(tools: successes + [failed]).labels(loaded: false), ["11 completed", "1 failed"])
        XCTAssertEqual(ChatActivityTally(tools: Array(successes.prefix(2)) + [unknown]).labels(loaded: false), ["2 completed", "1 unknown"])
        XCTAssertEqual(unknown.status.displayLabel, "paused_by_host")
    }

    private func event(_ input: ChatReplayFixtures.ActivityTool) -> ChatAgentEvent {
        let status: ChatToolStatus = switch input.status {
        case .running: .running
        case .succeeded: .succeeded
        case .failed: .failed
        case .cancelled: .other("cancelled")
        case .other(let value): .other(value)
        }
        return ChatAgentEvent(id: input.id, content: .tool(ChatTool(id: input.id, name: "Search", status: status)))
    }
}
