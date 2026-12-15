import ChatCore
import XCTest

final class ChatActionMenuTests: XCTestCase {
    private let prompt = ChatActionTarget.message(id: "prompt")
    private let reply = ChatActionTarget.message(id: "reply")
    private let code = ChatActionTarget.code(messageID: "reply", blockStartLine: 2)
    private let tool = ChatActionTarget.tool(id: "tool")
    private let waiting = ChatActionTarget.waiting(id: "waiting")
    private let request = ChatRequest(
        id: "request", requestID: "ask", kind: .tool, prompt: "Continue?",
        isAwaitingAnswer: true, answering: .enabled
    )

    func testContentMatrixAndDefaultHostPolicy() {
        var snapshot = makeSnapshot()
        XCTAssertEqual(snapshot.messageActions, ChatMessageActions(useAsDraft: .absent))
        XCTAssertEqual(snapshot.footer, .composer(ChatComposerState()))
        XCTAssertEqual(snapshot.waitingSummary.count, 1)

        assertActions(prompt, in: snapshot, are: [.copyMessage])
        assertActions(reply, in: snapshot, are: [.copyMessage])
        assertActions(code, in: snapshot, are: [.copyCode, .copyMessage])
        assertActions(tool, in: snapshot, are: [.showDetails, .copyText])
        assertActions(waiting, in: snapshot, are: [.copyText, .steer, .edit, .remove])

        snapshot.messageActions.useAsDraft = .enabled
        assertActions(prompt, in: snapshot, are: [.copyMessage, .useAsDraft])
        assertActions(reply, in: snapshot, are: [.copyMessage])
        assertActions(code, in: snapshot, are: [.copyCode, .copyMessage])
        assertActions(tool, in: snapshot, are: [.showDetails, .copyText])
        assertActions(waiting, in: snapshot, are: [.copyText, .steer, .edit, .remove])
    }

    func testHarnessCardsAndOtherNonMessageContentDoNotGetMessageActions() {
        var snapshot = makeSnapshot()
        snapshot.messageActions.useAsDraft = .enabled
        let markup = [
            "<bash-input>pwd</bash-input><bash-stdout>/tmp</bash-stdout>",
            "<command-name>/help</command-name><command-message>help</command-message>",
            "<teammate-message teammate_id=\"agent\">Hello</teammate-message>",
        ]
        for (index, text) in markup.enumerated() {
            let card = ChatMessage(id: "card-\(index)", role: .user, text: text)
            XCTAssertNotNil(card.envelope, text)
            snapshot.turns.append(ChatTurn(id: card.id, prompt: card))
            assertActions(.message(id: card.id), in: snapshot, are: [])
        }

        snapshot.turns[0].entries.append(.request(request))
        snapshot.openingContext = ChatOpeningContext(id: "opening", label: "Objective", text: "Read this")
        snapshot.operations = [ChatOperation(
            id: "failed", text: "try again", kind: .refused, title: "Not sent", detail: "", actions: [.copyText]
        )]
        for id in ["request", "opening", "failed", "group", "waiting"] {
            assertActions(.message(id: id), in: snapshot, are: [])
        }
        XCTAssertEqual(snapshot.operations.first?.actions, [.copyText])
        // The reply includes a table beginning on line 6. Only a fence creates a code target.
        assertActions(.code(messageID: "reply", blockStartLine: 6), in: snapshot, are: [])
        assertActions(.code(messageID: "prompt"), in: snapshot, are: [])
    }

    func testReadOnlyKeepsCopyAndInspectionEvenWithARequest() {
        var snapshot = makeSnapshot()
        snapshot.messageActions.useAsDraft = .enabled
        snapshot.offWindowPendingRequest = request
        snapshot.input = .readOnly(ChatNotice(id: "read", kind: .readOnly, title: "View only"))

        assertActions(prompt, in: snapshot, are: [.copyMessage])
        assertActions(reply, in: snapshot, are: [.copyMessage])
        assertActions(code, in: snapshot, are: [.copyCode, .copyMessage])
        assertActions(tool, in: snapshot, are: [.showDetails, .copyText])
        assertActions(waiting, in: snapshot, are: [.copyText])
        for target in [prompt, reply, code, tool, waiting] {
            XCTAssertTrue(ChatActionMenu.actions(for: target, in: snapshot).allSatisfy { $0.control.isEnabled })
        }
    }

    func testRequestHoldsDraftReuseAndQueueEditButLeavesDelete() {
        var snapshot = makeSnapshot()
        snapshot.messageActions.useAsDraft = .enabled
        snapshot.offWindowPendingRequest = request
        let reason = ChatControl.disabled(reason: ChatWaitingMessage.answerFirstReason)

        XCTAssertEqual(ChatActionMenu.actions(for: prompt, in: snapshot).map(\.control), [.enabled, reason])
        XCTAssertEqual(ChatActionMenu.actions(for: waiting, in: snapshot).map(\.control),
                       [.enabled, reason, reason, .enabled])

        snapshot.offWindowPendingRequest = nil
        snapshot.turns[0].entries.append(.request(request))
        XCTAssertEqual(ChatActionMenu.actions(for: prompt, in: snapshot).last?.control, reason)
        snapshot.turns[0].entries.removeLast()
        XCTAssertEqual(ChatActionMenu.actions(for: prompt, in: snapshot).last?.control, .enabled)
    }

    func testDraftConflictsUseTheExistingEditReasons() throws {
        let files = ChatAttachmentTray(items: [ChatAttachmentPreview(id: "file", name: "notes.txt", kind: .file)])
        let conflicts: [(ChatComposerState, Bool)] = [
            (ChatComposerState(attachments: files), false),
            (ChatComposerState(), true),
            (ChatComposerState(isSubmitting: true), false),
            (ChatComposerState(isEditable: false), false),
            (ChatComposerState(recording: ChatRecordingState(phase: .preparing)), false),
            (ChatComposerState(recording: ChatRecordingState(phase: .listening)), false),
            (ChatComposerState(recording: ChatRecordingState(phase: .transcribing)), false),
        ]
        var snapshot = makeSnapshot()
        snapshot.messageActions.useAsDraft = .enabled
        for (composer, hasQuote) in conflicts {
            snapshot.input = .composer(composer)
            let screen = ChatActionScreen(hasQuote: hasQuote)
            let reason = try XCTUnwrap(ChatWaitingMessage.editConflict(composer: composer, hasQuote: hasQuote))
            let disabled = ChatControl.disabled(reason: reason)
            XCTAssertEqual(ChatActionMenu.actions(for: prompt, in: snapshot, screen: screen).map(\.control),
                           [.enabled, disabled])
            XCTAssertEqual(ChatActionMenu.actions(for: waiting, in: snapshot, screen: screen).map(\.control),
                           [.enabled, .enabled, disabled, .enabled])
        }
    }

    func testAbsentAndDisabledHostControlsAndQueueChangeReasons() {
        var snapshot = makeSnapshot()
        let checking = ChatControl.disabled(reason: "Checking access.")
        snapshot.messageActions.useAsDraft = checking
        snapshot.waiting[0].steer = .absent
        snapshot.waiting[0].edit = checking

        XCTAssertEqual(ChatActionMenu.actions(for: prompt, in: snapshot).last?.control, checking)
        assertActions(waiting, in: snapshot, are: [.copyText, .edit, .remove])
        XCTAssertEqual(ChatActionMenu.actions(for: waiting, in: snapshot).map(\.control),
                       [.enabled, checking, .enabled])

        for activity in [ChatWaitingMessage.Activity.withdrawing, .removing, .steering, .checking] {
            snapshot.waiting[0].activity = activity
            let held = snapshot.waiting[0].holding(requestPending: false, editConflict: nil)
            XCTAssertEqual(ChatActionMenu.actions(for: waiting, in: snapshot).map(\.control),
                           [.enabled, held.edit, held.remove])
        }

        snapshot.offWindowPendingRequest = request
        snapshot.messageActions.useAsDraft = .absent
        snapshot.waiting[0].edit = .absent
        snapshot.waiting[0].remove = .absent
        assertActions(prompt, in: snapshot, are: [.copyMessage])
        assertActions(waiting, in: snapshot, are: [.copyText])
    }

    func testSharedMetadataAndConfirmations() throws {
        var snapshot = makeSnapshot()
        snapshot.messageActions.useAsDraft = .enabled
        for target in [prompt, waiting] {
            XCTAssertTrue(ChatActionMenu.actions(for: target, in: snapshot).allSatisfy { $0.confirmation == nil })
        }

        let screen = ChatActionScreen(draftHasWords: true, showsToolDetails: true)
        let reuse = try XCTUnwrap(ChatActionMenu.actions(for: prompt, in: snapshot, screen: screen).last)
        XCTAssertEqual(reuse.title, "Use as draft")
        XCTAssertEqual(reuse.symbolName, "square.and.pencil")
        XCTAssertEqual(reuse.confirmation?.title, "Add to the end of your draft?")
        XCTAssertEqual(reuse.confirmation?.confirmLabel, "Add to draft")
        XCTAssertEqual(reuse.confirmation?.message, "The prompt will be added after a blank line.")
        let queue = ChatActionMenu.actions(for: waiting, in: snapshot, screen: screen)
        XCTAssertEqual(queue.map(\.title), ["Copy text", "Steer", "Edit", "Delete"])
        XCTAssertEqual(queue.map(\.symbolName), ["doc.on.doc", "arrow.turn.down.right", "pencil", "trash"])
        XCTAssertEqual(queue.map(\.group), [.message, .queue, .queue, .destructive])
        XCTAssertEqual(queue.map(\.isDestructive), [false, false, false, true])
        XCTAssertEqual(queue.compactMap(\.confirmation).map(\.title), ["Add to the end of your draft?"])
        XCTAssertEqual(queue.first { $0.kind == .edit }?.confirmation?.message, "Sending it again puts it last.")
        let codeActions = ChatActionMenu.actions(for: code, in: snapshot)
        XCTAssertEqual(codeActions.map(\.title), ["Copy code", "Copy message"])
        XCTAssertEqual(codeActions.map(\.group), [.content, .message])
        XCTAssertEqual(ChatActionMenu.actions(for: tool, in: snapshot).map(\.title), ["Show details", "Copy text"])
        XCTAssertEqual(ChatActionMenu.actions(for: tool, in: snapshot, screen: screen).map(\.title),
                       ["Hide details", "Copy text"])
    }

    func testTargetsMustStillExistAndHaveTheExpectedType() {
        var snapshot = makeSnapshot()
        assertActions(.tool(id: "group"), in: snapshot, are: [])
        assertActions(.tool(id: "reply"), in: snapshot, are: [])
        assertActions(.waiting(id: "prompt"), in: snapshot, are: [])
        assertActions(.tool(id: "nested-tool"), in: snapshot, are: [.showDetails, .copyText])

        snapshot.turns[0].entries[0] = .message(ChatMessage(id: "reply", role: .assistant, text: "Corrected"))
        assertActions(code, in: snapshot, are: [])
        assertActions(reply, in: snapshot, are: [.copyMessage])
        snapshot.turns.removeAll()
        snapshot.waiting.removeAll()
        for target in [prompt, reply, code, tool, waiting, .tool(id: "nested-tool")] {
            assertActions(target, in: snapshot, are: [])
        }
    }

    func testDraftAppendingUsesOneRuleForReturnedOrReusedText() {
        let reused = "  Keep indentation\n"
        XCTAssertEqual(ChatDraft.appending(reused, to: ""), reused)
        XCTAssertEqual(ChatDraft.appending(reused, to: " \t\r\n\u{00a0}"), reused)
        XCTAssertEqual(ChatDraft.appending(reused, to: "  existing  "), "  existing  \n\n" + reused)
        XCTAssertEqual(ChatDraft.appending(reused, to: "existing\n"), "existing\n\n\n" + reused)
    }

    private func assertActions(
        _ target: ChatActionTarget, in snapshot: ChatSnapshot, are expected: [ChatAction.Kind],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(ChatActionMenu.actions(for: target, in: snapshot).map(\.kind), expected, file: file, line: line)
    }

    private func makeSnapshot() -> ChatSnapshot {
        ChatSnapshot(
            conversationID: "chat", phase: .idle, turns: [
                ChatTurn(id: "turn", prompt: ChatMessage(id: "prompt", role: .user, text: "Please do this."), entries: [
                    .message(ChatMessage(id: "reply", role: .assistant, text: """
                    Here is the result.

                    ```swift
                        let count = 2
                    ```

                    | A | B |
                    | - | - |
                    | 1 | 2 |
                    """)),
                    .activity(ChatActivityGroup(id: "group", tools: [
                        ChatTool(id: "tool", name: "read", summary: "Read notes", status: .succeeded),
                    ])),
                    .event(ChatAgentEvent(id: "agent", content: .subagent(ChatSubagent(
                        name: "Worker", progress: ChatProgress(.succeeded, label: "Done")
                    )), children: [
                        ChatAgentEvent(id: "nested-event", content: .tool(ChatTool(
                            id: "nested-tool", name: "read", status: .succeeded
                        ))),
                    ])),
                ]),
            ],
            turnControls: ChatTurnControls(turnID: "turn"),
            waiting: [ChatWaitingMessage(id: "waiting", text: "Next prompt", steer: .enabled)],
            input: .composer(ChatComposerState())
        )
    }
}
