@testable import ChatCore
import XCTest

/// Send, Queue, Steer and Stop while the agent is busy: what each button is
/// for, when it is drawn, why it is off and the one intent a tap emits.
final class ChatBusyTurnActionTests: XCTestCase {
    private let message = ChatOutgoingMessage(text: "Run the tests next")

    private func queueIntent(offeredLocation: ChatWaitingMessage.Location) -> ChatIntent {
        var queuedMessage = message
        queuedMessage.offeredQueueLocation = offeredLocation
        return .queue(queuedMessage)
    }

    private func layout(
        _ draft: String = "Run the tests next",
        mode: ChatSubmitControl.Mode,
        messageControl: ChatControl = .enabled,
        files: Int = 0,
        filesControl: ChatControl = .enabled,
        turn: ChatTurnControls = ChatTurnControls(),
        commands: ChatControl = .disabled(reason: "Slash commands need an idle turn."),
        recording: ChatRecordingPhase = .notOffered,
        isSubmitting: Bool = false,
        sendNotice: ChatNotice? = nil,
        quote: ChatQuote? = nil
    ) -> ChatComposerLayout {
        var composer = ChatComposerState(
            isSubmitting: isSubmitting,
            submit: ChatSubmitControl(mode: mode, message: messageControl, files: filesControl),
            sendNotice: sendNotice,
            useCommands: commands,
            recording: ChatRecordingState(phase: recording),
            quoting: ChatQuoting(control: .enabled)
        )
        composer.attachments.items = (0..<files).map { ChatAttachmentPreview(id: "f\($0)", name: "f", kind: .file) }
        return ChatComposerLayout(draft: draft, composer: composer, turn: turn, quote: quote)
    }

    private let running = ChatTurnControls(turnID: "turn-1", cancel: .enabled, steer: .enabled)

    // MARK: - Send

    func testSendStartsATurnNowAndOffersNoSteer() {
        let idle = layout(mode: .send, turn: ChatTurnControls(turnID: "turn-1", steer: .enabled))
        XCTAssertEqual(idle.primaryAction, .send)
        XCTAssertEqual(idle.submitIntent(for: message), .send(message))
        XCTAssertEqual(idle.steer, .absent, "there is nothing running to steer while the host takes a send")
        XCTAssertNil(idle.steerIntent(for: message))
        XCTAssertNil(idle.timingHint)
        XCTAssertEqual(idle.sendSymbol, "arrow.up")
        XCTAssertEqual(idle.sendAccessibilityLabel(isUploading: false), "Send")

        let fileOnly = layout("", mode: .send, files: 1)
        XCTAssertEqual(fileOnly.submitIntent(for: message), .send(message), "a file alone is a message")
    }

    func testASendThatCannotGoNowStaysASendAndSaysWhy() {
        let busy = layout(mode: .send, messageControl: .disabled(reason: "Agent got busy. Queue instead."))
        XCTAssertEqual(busy.primaryAction, .send, "a late Send never turns into Queue")
        XCTAssertFalse(busy.canSubmit)
        XCTAssertNil(busy.submitIntent(for: message), "a tap emits nothing at all")
        XCTAssertEqual(busy.submitBlockedReason, "Agent got busy. Queue instead.")

        let notice = ChatNotice(id: "n", kind: .connection, title: "Reconnecting…")
        let unnamed = layout(mode: .send, messageControl: .disabled(reason: ""), sendNotice: notice)
        XCTAssertEqual(unnamed.submitBlockedReason, "", "the host's own reason wins, even an empty one")
        let fromNotice = layout(mode: .send, messageControl: .absent, sendNotice: notice)
        XCTAssertEqual(fromNotice.submitBlockedReason, "Reconnecting…", "without one the send notice explains")
    }

    // MARK: - Queue, at either destination

    func testQueueOnHostSaysItWaitsAndWhere() {
        let queued = layout(mode: .queueOnHost, turn: running)
        XCTAssertEqual(queued.primaryAction, .queue(.host))
        XCTAssertTrue(queued.queues)
        XCTAssertEqual(queued.submitIntent(for: message), queueIntent(offeredLocation: .host))
        XCTAssertEqual(queued.sendSymbol, "clock.arrow.circlepath")
        XCTAssertEqual(queued.sendAccessibilityLabel(isUploading: false), "Queue message")
        XCTAssertEqual(queued.timingHint, ChatComposerLayout.queueOrSteerHint, "both timings are on screen")
        XCTAssertEqual(ChatWaitingMessage.Location.host.label, "On host")
    }

    func testQueueOnDeviceSaysItWaitsHere() {
        let queued = layout(mode: .queueOnDevice, turn: running)
        XCTAssertEqual(queued.primaryAction, .queue(.device))
        XCTAssertEqual(queued.submitIntent(for: message), queueIntent(offeredLocation: .device))
        XCTAssertEqual(ChatWaitingMessage.Location.device.label, "On this device")

        let withoutSteer = layout(mode: .queueOnDevice, turn: ChatTurnControls(turnID: "turn-1", cancel: .enabled))
        XCTAssertEqual(withoutSteer.timingHint, ChatComposerLayout.queueHint, "Queue alone still says it waits")
    }

    func testAQueueThatIsOffKeepsItsMeaningAndReason() {
        let full = layout(mode: .queueOnHost, messageControl: .disabled(reason: "The queue is full."), turn: running)
        XCTAssertEqual(full.primaryAction, .queue(.host))
        XCTAssertEqual(full.sendSymbol, "clock.arrow.circlepath")
        XCTAssertFalse(full.queues, "a tap would do nothing")
        XCTAssertNil(full.submitIntent(for: message))
        XCTAssertEqual(full.submitBlockedReason, "The queue is full.")
        XCTAssertEqual(full.steer, .disabled(reason: "The queue is full."), "Steer stays drawn and says why")
    }

    // MARK: - Files: the host's word against this device's rule

    func testTheHostDecidesWhetherFilesWaitInItsQueue() {
        let held = layout("", mode: .queueOnHost, files: 2, turn: running)
        XCTAssertTrue(held.canSubmit, "a host that says it holds files holds them")
        XCTAssertEqual(held.submitIntent(for: message), queueIntent(offeredLocation: .host))
        XCTAssertEqual(held.steer, .absent, "files are never steered")
        XCTAssertEqual(held.timingHint, ChatComposerLayout.queueHint)

        let refused = layout(
            mode: .queueOnHost, files: 1, filesControl: .disabled(reason: "The host can't hold files yet."), turn: running
        )
        XCTAssertEqual(refused.primaryAction, .queue(.host))
        XCTAssertNil(refused.submitIntent(for: message), "the text is not sent alone")
        XCTAssertEqual(refused.submitBlockedReason, "The host can't hold files yet.")
        XCTAssertEqual(refused.steer, .absent)
    }

    func testFilesNeverWaitOnThisDevice() {
        for filesControl in [ChatControl.enabled, .disabled(reason: "Files are off.")] {
            let blocked = layout(mode: .queueOnDevice, files: 1, filesControl: filesControl, turn: running)
            XCTAssertEqual(blocked.primaryAction, .queue(.device), "\(filesControl)")
            XCTAssertEqual(blocked.sendSymbol, "clock.arrow.circlepath")
            XCTAssertFalse(blocked.canSubmit)
            XCTAssertNil(blocked.submitIntent(for: message), "neither the files nor the text alone go")
            XCTAssertEqual(blocked.steer, .absent)
            XCTAssertTrue(blocked.showsSend, "the button stays, off, with the files kept")
        }
        XCTAssertEqual(
            layout(mode: .queueOnDevice, files: 1, turn: running).submitBlockedReason,
            ChatComposerLayout.filesCannotWaitReason
        )
        XCTAssertEqual(
            layout(mode: .queueOnDevice, files: 1, filesControl: .disabled(reason: "Files are off."), turn: running)
                .submitBlockedReason,
            "Files are off.",
            "the host's own reason comes first"
        )
        let sendable = layout(mode: .send, files: 1)
        XCTAssertEqual(sendable.submitIntent(for: message), .send(message), "once Send is back, files go")
    }

    // MARK: - Stop

    func testStopIsTheHostsControlWhateverTheDraftHolds() {
        let stops: [ChatControl] = [.absent, .disabled(reason: "Stopping…"), .enabled]
        let drafts = ["", "Run the tests next", "/compact"]
        let phases: [ChatRecordingPhase] = [.notOffered, .listening, .transcribing]
        for cancel in stops {
            for mode in [ChatSubmitControl.Mode.send, .queueOnHost, .queueOnDevice] {
                for draft in drafts { for files in [0, 1] { for phase in phases { for submitting in [false, true] {
                    let turn = ChatTurnControls(turnID: "turn-1", cancel: cancel, steer: .enabled)
                    let stopping = layout(draft, mode: mode, files: files, turn: turn, recording: phase, isSubmitting: submitting)
                    XCTAssertEqual(stopping.stop, cancel)
                    XCTAssertEqual(stopping.showsStop, cancel.isOffered)
                    XCTAssertEqual(stopping.stopIntent, cancel.isEnabled ? .cancelTurn(turnID: "turn-1") : nil)
                } } } }
            }
        }
        let empty = layout("", mode: .queueOnHost, turn: running)
        XCTAssertTrue(empty.showsStop)
        XCTAssertFalse(empty.showsSend, "Stop stands alone with an empty field")
        XCTAssertEqual(empty.steer, .absent, "and nothing to steer")
        XCTAssertEqual(empty.stopIntent, .cancelTurn(turnID: "turn-1"))

        let unnamed = layout(mode: .queueOnHost, turn: ChatTurnControls(cancel: .enabled))
        XCTAssertEqual(unnamed.stopIntent, .cancelTurn(turnID: nil), "a host that names no turn still stops")
    }

    // MARK: - Steer

    func testSteerNamesTheTurnItWasDrawnFor() {
        let matching = layout(mode: .queueOnHost, turn: running)
        XCTAssertEqual(matching.steer, .enabled)
        XCTAssertTrue(matching.canSteer)
        XCTAssertEqual(matching.steerIntent(for: message), .steer(message, turnID: "turn-1"))

        let next = layout(mode: .queueOnHost, turn: ChatTurnControls(turnID: "turn-2", cancel: .enabled, steer: .enabled))
        XCTAssertEqual(next.steerIntent(for: message), .steer(message, turnID: "turn-2"))
    }

    func testSteerIsAbsentWhereItIsNotOffered() {
        let cases: [(String, ChatComposerLayout)] = [
            ("not advertised", layout(mode: .queueOnHost, turn: ChatTurnControls(turnID: "turn-1", cancel: .enabled))),
            ("no turn named", layout(mode: .queueOnHost, turn: ChatTurnControls(cancel: .enabled, steer: .enabled))),
            ("idle", layout(mode: .send, turn: running)),
            ("files", layout(mode: .queueOnHost, files: 1, turn: running)),
            ("quote", layout(mode: .queueOnHost, turn: running, commands: .enabled, quote: ChatQuote(id: "q", conversationID: "c", messageID: "m", text: "x"))),
            ("empty", layout("  ", mode: .queueOnHost, turn: running)),
        ]
        for (name, steerless) in cases {
            XCTAssertEqual(steerless.steer, .absent, name)
            XCTAssertNil(steerless.steerIntent(for: message), name)
            let waits = ["not advertised", "no turn named", "files"].contains(name)
            XCTAssertEqual(steerless.timingHint, waits ? ChatComposerLayout.queueHint : nil, name)
        }
    }

    func testAHeldSteerStaysDrawnAndSaysWhy() {
        let checking = layout(
            mode: .queueOnHost,
            turn: ChatTurnControls(turnID: "turn-1", cancel: .enabled, steer: .disabled(reason: "Checking access"))
        )
        XCTAssertEqual(checking.steer, .disabled(reason: "Checking access"), "a held Steer no longer disappears")
        XCTAssertFalse(checking.canSteer)
        XCTAssertNil(checking.steerIntent(for: message))
        XCTAssertEqual(checking.timingHint, ChatComposerLayout.queueOrSteerHint)
        XCTAssertEqual(checking.submitIntent(for: message), queueIntent(offeredLocation: .host), "Queue is unaffected")

        let command = layout("/compact", mode: .queueOnHost, turn: running)
        XCTAssertEqual(command.steer, .disabled(reason: "A slash command can't steer a turn."))
        XCTAssertNil(command.submitIntent(for: message))
        XCTAssertEqual(command.submitBlockedReason, "Slash commands need an idle turn.")

        let dictating = layout(mode: .queueOnDevice, turn: running, recording: .transcribing)
        XCTAssertEqual(dictating.steer, .disabled(reason: "Wait for dictation to finish."))
        XCTAssertEqual(dictating.submitBlockedReason, "Wait for dictation to finish.")

        let sending = layout(mode: .queueOnHost, turn: running, isSubmitting: true)
        XCTAssertEqual(sending.steer, .disabled(reason: "Still sending the last message."))
    }

    // MARK: - Rules that came before

    func testAQuoteIsStillOnlySentDirectly() {
        let busy = layout("Why?", mode: .queueOnHost, turn: running, commands: .enabled, quote: ChatQuote(id: "q", conversationID: "c", messageID: "m", text: "x"))
        XCTAssertEqual(busy.primaryAction, .send, "a quote never waits")
        XCTAssertNil(busy.submitIntent(for: message))
        XCTAssertEqual(busy.submitBlockedReason, ChatQuoteProblem.notNow.message)
        XCTAssertEqual(busy.steer, .absent)

        let idle = layout("Why?", mode: .send, commands: .enabled, quote: ChatQuote(id: "q", conversationID: "c", messageID: "m", text: "x"))
        XCTAssertTrue(idle.canSubmit)
        XCTAssertNil(idle.submitBlockedReason)
    }

    func testOldInitializersStillReadTheSame() {
        let old = ChatComposerLayout(
            draft: "later", canSend: false, canQueue: true, hasSendNotice: true,
            stagedFileCount: 0, isUploading: false, canUseSlashCommands: true, canStop: true, canSteer: true
        )
        XCTAssertEqual(old.primaryAction, .queue(.device))
        XCTAssertTrue(old.canSteer)
        XCTAssertEqual(old.steer, .enabled)
        XCTAssertEqual(old.stop, .enabled)
        XCTAssertNil(old.steerIntent(for: message), "without a turn identifier no Steer intent can be built")
        XCTAssertEqual(old.submitIntent(for: message), queueIntent(offeredLocation: .device))
    }
}

/// Waiting messages, pending steers and the line that sums them up.
final class ChatWaitingProgressTests: XCTestCase {
    func testOlderHostsGetQuietDefaults() {
        let row = ChatWaitingMessage(id: "q1", text: "Run the tests next", steer: .enabled, failure: nil)
        XCTAssertEqual(row.location, .unknown)
        XCTAssertEqual(row.activity, .waiting)
        XCTAssertNil(row.location.label)
        XCTAssertNil(row.activity.label)

        let snapshot = ChatSnapshot(conversationID: "c", phase: .working, waiting: [row], input: .composer(ChatComposerState()))
        XCTAssertTrue(snapshot.pendingSteers.isEmpty)
        XCTAssertEqual(snapshot.waitingSummary.count, 1)
        XCTAssertNil(snapshot.waitingSummary.location, "an unknown location is never guessed")
    }

    func testARowBeingChangedStaysWhereItIsAndCountsOnce() {
        let rows = [
            ChatWaitingMessage(id: "q1", text: "Run the tests next", location: .host, activity: .steering),
            ChatWaitingMessage(id: "q2", text: "Summarize failures", location: .host),
        ]
        let summary = ChatWaitingSummary(waiting: rows)
        XCTAssertEqual(summary.count, 2)
        XCTAssertEqual(summary.countLabel, "2 queued")
        XCTAssertEqual(summary.next?.id, "q1", "the host's order is kept")
        XCTAssertEqual(summary.location, .host)
        XCTAssertEqual(summary.changingCount, 1)
        XCTAssertEqual(rows[0].activity.label, "Steering…")
        XCTAssertFalse(summary.hasProblems)
    }

    func testAPendingDraftSteerIsNeverQueued() {
        var snapshot = ChatSnapshot(conversationID: "c", phase: .working, input: .composer(ChatComposerState()))
        snapshot.pendingSteers = [ChatPendingSteer(id: "op-7")]
        XCTAssertEqual(snapshot.waitingSummary.count, 0)
        XCTAssertNil(snapshot.waitingSummary.countLabel)
        XCTAssertEqual(snapshot.waitingSummary.pendingSteerCount, 1)
        XCTAssertFalse(snapshot.waitingSummary.isEmpty, "a pending steer is still something to show")
        XCTAssertEqual(snapshot.pendingSteers[0].status.label, "Steering…")
        XCTAssertEqual(ChatPendingSteer(id: "op-7", status: .checking).status.label, "Checking…")

        snapshot.waiting = [ChatWaitingMessage(id: "q1", text: "Include the logs", location: .device)]
        XCTAssertEqual(snapshot.waitingSummary.count, 1, "the steer stays outside the count")
        XCTAssertEqual(snapshot.waitingSummary.location, .device)
    }

    func testMixedPlacesAndFailuresAreReportedNotHidden() {
        let rows = [
            ChatWaitingMessage(id: "q1", text: "a", location: .host),
            ChatWaitingMessage(id: "q2", text: "b", failure: "The host refused the change.", location: .device),
            ChatWaitingMessage(id: "q3", text: "c", location: .unknown, activity: .checking),
        ]
        let summary = ChatWaitingSummary(waiting: rows)
        XCTAssertNil(summary.location)
        XCTAssertEqual(summary.failureCount, 1)
        XCTAssertTrue(summary.hasProblems)
        XCTAssertEqual(summary.changingCount, 1)
        XCTAssertTrue(ChatWaitingSummary(waiting: []).isEmpty)
        XCTAssertNil(ChatWaitingSummary(waiting: [
            ChatWaitingMessage(id: "q1", text: "a", location: .host),
            ChatWaitingMessage(id: "q2", text: "b", location: .unknown),
        ]).location, "one unknown place makes the shared place unknown")
    }

    func testARequestTakesTheFooterAndLeavesTheQueueAlone() {
        let request = ChatRequest(id: "r", requestID: "r", kind: .tool, prompt: "Allow?", isAwaitingAnswer: true)
        let turn = ChatTurn(id: "t", entries: [.request(request)])
        let rows = [ChatWaitingMessage(id: "q1", text: "Run the tests next", location: .host)]
        let snapshot = ChatSnapshot(
            conversationID: "c", phase: .awaitingAnswer, turns: [turn],
            turnControls: ChatTurnControls(turnID: "t", cancel: .enabled, steer: .enabled),
            waiting: rows, pendingSteers: [ChatPendingSteer(id: "op-1")],
            input: .composer(ChatComposerState(submit: ChatSubmitControl(mode: .queueOnHost)))
        )
        XCTAssertEqual(snapshot.footer, .request(request))
        XCTAssertEqual(snapshot.waiting, rows)
        XCTAssertEqual(snapshot.waitingSummary.count, 1)
        XCTAssertEqual(snapshot.waitingSummary.pendingSteerCount, 1)
    }
}
