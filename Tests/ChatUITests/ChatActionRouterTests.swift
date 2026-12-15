import ChatCore
@testable import ChatUI
import XCTest

@MainActor
final class ChatActionRouterTests: XCTestCase {
    private lazy var router = ChatActionRouter(copy: { [weak self] in self?.copies.append($0) })
    private var copies: [String] = []
    private var intents: [ChatIntent] = []
    private var confirmations: [(ChatActionRouter.Selection, ChatActionConfirmation)] = []

    private func snapshot(id: String = "chat", reply: String = "**Original**", readOnly: Bool = false) -> ChatSnapshot {
        ChatSnapshot(
            conversationID: id, phase: .idle,
            turns: [ChatTurn(id: "turn", prompt: .init(id: "prompt", role: .user, text: "Hello"), entries: [
                .message(.init(id: "reply", role: .assistant, text: reply)),
                .activity(.init(id: "tool", tools: [ChatTool(id: "tool", name: "Bash", summary: "swift test", status: .succeeded)])),
            ])],
            turnControls: .init(turnID: "run"),
            waiting: [.init(id: "waiting", text: "Later", steer: .enabled)],
            input: readOnly
                ? .readOnly(ChatNotice(id: "view", kind: .readOnly, title: "Read only"))
                : .composer(ChatComposerState())
        )
    }

    private func update(_ snapshot: ChatSnapshot, screen: ChatActionScreen = .init()) {
        router.update(snapshot: snapshot, screen: screen, onIntent: { self.intents.append($0) }) { selection, confirmation in
            self.confirmations.append((selection, confirmation))
        }
    }

    func testMenuUsesCurrentTextAndInvalidatesAcrossAccessAndConversationChanges() async {
        let target = ChatActionTarget.message(id: "reply")
        update(snapshot())
        let oldScope = router.scope
        update(snapshot(reply: "**Original**\n\nStreaming"))
        XCTAssertEqual(router.perform(.copyMessage, on: target, scope: oldScope), .copied("**Original**\n\nStreaming"))
        update(.accessLost(conversationID: "chat", reason: .init(id: "lost", kind: .readOnly, title: "Lost access")))
        XCTAssertNil(router.perform(.copyMessage, on: target, scope: oldScope))
        update(snapshot())
        XCTAssertNil(router.perform(.copyMessage, on: target, scope: oldScope))
        let restoredScope = router.scope
        update(snapshot(id: "replacement"))
        XCTAssertNil(router.perform(.copyMessage, on: target, scope: restoredScope))
        XCTAssertEqual(router.perform(.copyMessage, on: target, scope: router.scope), .copied("**Original**"))
        XCTAssertEqual(copies, ["**Original**\n\nStreaming", "**Original**"])
        XCTAssertTrue(intents.isEmpty)
    }

    func testCodeTargetsCopyCurrentFenceAndRejectRemovedFence() async {
        update(snapshot(reply: "Words\n\n```swift\n    first()\n```"))
        let target = ChatActionTarget.code(messageID: "reply", blockStartLine: 2)
        let scope = router.scope
        update(snapshot(reply: "Words\n\n```swift\n    first()\n    second()\n```"))
        XCTAssertEqual(router.perform(.copyCode, on: target, scope: scope), .copied("    first()\n    second()"))
        update(snapshot(reply: "Words"))
        XCTAssertNil(router.perform(.copyCode, on: target, scope: scope))
        XCTAssertEqual(copies, ["    first()\n    second()"])
        XCTAssertTrue(intents.isEmpty)
    }

    func testQueueActionsUseCurrentControlsAndIntentArguments() async {
        var current = snapshot()
        update(current)
        let target = ChatActionTarget.waiting(id: "waiting")
        let scope = router.scope
        current.turnControls.turnID = "latest-run"
        update(current, screen: .init(draftHasWords: true))
        router.perform(.steer, on: target, scope: scope)
        router.perform(.edit, on: target, scope: scope)
        router.perform(.remove, on: target, scope: scope)
        XCTAssertEqual(intents, [.steerWaiting(messageID: "waiting", turnID: "latest-run"), .removeWaiting(messageID: "waiting")])
        XCTAssertEqual(confirmations.map { $0.0.target }, [target])
        XCTAssertEqual(confirmations.first?.1.message, "Sending it again puts it last.")
        update(snapshot(readOnly: true))
        XCTAssertEqual(router.actions(for: target).map(\.kind), [.copyText])
        router.perform(.remove, on: target, scope: scope)
        XCTAssertEqual(intents.count, 2)
    }

    func testReadOnlyToolCopyAndInspectionStayLocal() async {
        update(snapshot(readOnly: true))
        let target = ChatActionTarget.tool(id: "tool")
        XCTAssertEqual(router.actions(for: target).map(\.title), ["Show details", "Copy text"])
        XCTAssertEqual(router.actions(for: target, showsToolDetails: true).map(\.title), ["Hide details", "Copy text"])
        var toggles = 0
        router.perform(.showDetails, on: target, scope: router.scope, toggleDetails: { toggles += 1 })
        router.perform(.copyText, on: target, scope: router.scope)
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(copies, ["swift test"])
        XCTAssertTrue(intents.isEmpty)
    }

    func testPresentersKeepModelOrderAndOmitDisabledAccessibilityActions() async {
        let snapshot = snapshot()
        let screen = ChatActionScreen(draftHasWords: true, hasQuote: true)
        update(snapshot, screen: screen)
        for target: ChatActionTarget in [.message(id: "prompt"), .message(id: "reply"), .tool(id: "tool"), .waiting(id: "waiting")] {
            let model = ChatActionMenu.actions(for: target, in: snapshot, screen: screen)
            let presented = router.actions(for: target)
            XCTAssertEqual(presented, model)
            XCTAssertEqual(ChatActionRouter.accessibilityActions(in: presented), model.filter(\.control.isEnabled))
        }
        let waiting = ChatActionTarget.waiting(id: "waiting")
        XCTAssertEqual(router.actions(for: waiting).map(\.title), ["Copy text", "Steer", "Edit", "Delete"])
        XCTAssertEqual(ChatActionRouter.accessibilityActions(in: router.actions(for: waiting)).map(\.title), ["Copy text", "Steer", "Delete"])
        router.perform(.edit, on: waiting, scope: router.scope)
        XCTAssertTrue(confirmations.isEmpty)
    }

    func testDraftReuseRechecksPolicyAndAccessWhenAnOpenMenuIsTapped() async {
        var current = snapshot()
        current.messageActions.useAsDraft = .enabled
        let target = ChatActionTarget.message(id: "prompt")
        update(current, screen: .init(draftHasWords: true))
        let scope = router.scope
        XCTAssertEqual(router.actions(for: target).map(\.kind), [.copyMessage, .useAsDraft])

        current.messageActions.useAsDraft = .absent
        update(current, screen: .init(draftHasWords: true))
        XCTAssertNil(router.perform(.useAsDraft, on: target, scope: scope))
        XCTAssertEqual(router.scope, scope)

        current = snapshot(readOnly: true)
        current.messageActions.useAsDraft = .enabled
        update(current, screen: .init(draftHasWords: true))
        XCTAssertNil(router.perform(.useAsDraft, on: target, scope: scope))
        XCTAssertTrue(confirmations.isEmpty)
        XCTAssertTrue(intents.isEmpty)
    }

    func testDraftConfirmationRechecksEnabledActionAndUsesLivePromptText() async {
        var current = snapshot()
        current.messageActions.useAsDraft = .enabled
        let target = ChatActionTarget.message(id: "prompt")
        let screen = ChatActionScreen(draftHasWords: true)
        update(current, screen: screen)
        XCTAssertEqual(router.perform(.useAsDraft, on: target, scope: router.scope), .awaitingConfirmation)
        XCTAssertTrue(intents.isEmpty)
        guard let (selection, confirmation) = confirmations.first else { return XCTFail("Missing confirmation") }
        XCTAssertEqual(confirmation.message, "The prompt will be added after a blank line.")

        update(current, screen: .init(draftHasWords: true, hasQuote: true))
        XCTAssertNil(router.enabledAction(for: selection))
        router.confirm(selection)

        var missing = current
        missing.turns[0].prompt = nil
        update(missing, screen: screen)
        XCTAssertNil(router.enabledAction(for: selection))
        router.confirm(selection)
        XCTAssertTrue(intents.isEmpty)

        current.turns[0].prompt = .init(id: "prompt", role: .user, text: "Updated prompt")
        update(current, screen: screen)
        router.confirm(selection)
        XCTAssertEqual(intents, [.useAsDraft(messageID: "prompt", text: "Updated prompt")])
        XCTAssertTrue(copies.isEmpty)
    }
}
