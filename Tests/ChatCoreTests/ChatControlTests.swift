@testable import ChatCore
import XCTest

/// What the host app offers decides what is drawn and what a tap may do.
final class ChatControlTests: XCTestCase {
    private let off = ChatControl.disabled(reason: "Not now.")

    // MARK: - Missing capabilities

    func testNothingIsOfferedUnlessTheHostSaysSo() {
        let composer = ChatComposerState()
        XCTAssertFalse(composer.attachments.picking.isOffered)
        XCTAssertFalse(composer.attachments.pasting.isOffered)
        XCTAssertFalse(composer.useCommands.isOffered)
        XCTAssertTrue(composer.menu.isEmpty)
        XCTAssertEqual(composer.recording.phase, .notOffered)

        let turn = ChatTurnControls()
        let layout = ChatComposerLayout(draft: "hi", composer: composer, turn: turn)
        XCTAssertFalse(layout.showsMic)
        XCTAssertFalse(layout.showsStop)
        XCTAssertFalse(layout.canSteer)
        XCTAssertTrue(layout.canSubmit, "text alone is all a minimal host needs")

        let request = ChatRequest(id: "r", requestID: "r", kind: .tool, prompt: "?", isAwaitingAnswer: true)
        XCTAssertFalse(request.offersAnswers, "a request is not answerable by default")
    }

    func testAControlSaysWhyItIsOff() {
        XCTAssertFalse(ChatControl.absent.isOffered)
        XCTAssertNil(ChatControl.absent.disabledReason)
        XCTAssertTrue(off.isOffered)
        XCTAssertFalse(off.isEnabled)
        XCTAssertEqual(off.disabledReason, "Not now.")
        XCTAssertNil(ChatControl.enabled.disabledReason)
    }

    // MARK: - Control combinations

    /// Every combination of what a host can offer. The rules are the ones
    /// the composer promises whatever else is true.
    func testNoCombinationOfControlsBreaksAPromise() {
        let controls: [ChatControl] = [.absent, off, .enabled]
        let phases: [ChatRecordingPhase] = [.notOffered, .idle, .preparing, .listening, .transcribing, .unavailable("No")]
        var checked = 0
        for draft in ["", "  \n", "Next", "/compact"] {
            for mode in [ChatSubmitControl.Mode.send, .queueOnHost, .queueOnDevice] {
                for message in controls { for files in controls { for count in [0, 1] {
                    for submitting in [false, true] { for phase in phases { for cancel in controls { for steer in controls {
                        for turnID in [nil, "t"] {
                            var composer = ChatComposerState(
                                isSubmitting: submitting,
                                submit: ChatSubmitControl(mode: mode, message: message, files: files),
                                useCommands: off, recording: ChatRecordingState(phase: phase)
                            )
                            composer.attachments.items = (0..<count).map {
                                ChatAttachmentPreview(id: "\($0)", name: "f", kind: .file)
                            }
                            let layout = ChatComposerLayout(
                                draft: draft, composer: composer,
                                turn: ChatTurnControls(turnID: turnID, cancel: cancel, steer: steer)
                            )
                            func what() -> String { "\(draft) \(mode) \(message) \(files) \(count) \(submitting) \(phase) \(cancel) \(steer)" }
                            let isBlank = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            let holdsDraft = [.preparing, .listening, .transcribing].contains(phase)

                            if layout.canSubmit {
                                XCTAssertTrue((count > 0 ? files : message).isEnabled, what())
                                XCTAssertFalse(submitting || holdsDraft || (isBlank && count == 0), what())
                                XCTAssertFalse(draft.hasPrefix("/"), "commands are off: " + what())
                                XCTAssertEqual(layout.queues, mode.queues, "the button does what it says: " + what())
                                XCTAssertFalse(mode == .queueOnDevice && count > 0, "files never wait here: " + what())
                            }
                            if layout.canSteer {
                                XCTAssertTrue(steer.isEnabled && turnID != nil && layout.canSubmit && layout.queues, what())
                                XCTAssertEqual(count, 0, what())
                            }
                            XCTAssertEqual(layout.primaryAction.queues, mode.queues, "the button keeps its meaning while off: " + what())
                            XCTAssertEqual(layout.submitIntent(for: ChatOutgoingMessage(text: draft)) != nil, layout.canSubmit, what())
                            if layout.canSubmit { XCTAssertNil(layout.submitBlockedReason, what()) }
                            if layout.steer.isOffered {
                                XCTAssertTrue(steer.isOffered && turnID != nil && mode.queues && count == 0 && !isBlank, what())
                            }
                            if let held = steer.disabledReason, layout.steer.isOffered {
                                XCTAssertEqual(layout.steer, .disabled(reason: held), "a held Steer stays drawn and says why: " + what())
                            }
                            XCTAssertEqual(layout.canSteer, layout.steerIntent(for: ChatOutgoingMessage(text: draft)) != nil, what())
                            XCTAssertEqual(layout.stop, cancel, "Stop is the host's control alone: " + what())
                            XCTAssertEqual(layout.showsStop, cancel.isOffered, what())
                            XCTAssertTrue(layout.showsSend || layout.showsStop, "the main slot is never empty: " + what())
                            XCTAssertEqual(layout.showsMic, phase != .notOffered, what())
                            checked += 1
                        }
                    } } } }
                } } }
            }
        }
        XCTAssertEqual(checked, 4 * 3 * 9 * 2 * 2 * 6 * 9 * 2)
    }

    func testAFileAloneGoesOutButNeverWaitsOnThisDevice() {
        var composer = ChatComposerState()
        composer.attachments.items = [ChatAttachmentPreview(id: "f", name: "a.png", kind: .image)]
        func layout(_ mode: ChatSubmitControl.Mode) -> ChatComposerLayout {
            composer.submit.mode = mode
            return ChatComposerLayout(draft: "", composer: composer, turn: ChatTurnControls(turnID: "t", steer: .enabled))
        }
        XCTAssertTrue(layout(.send).canSubmit)
        XCTAssertFalse(layout(.send).queues)
        XCTAssertTrue(layout(.queueOnHost).canSubmit)
        XCTAssertTrue(layout(.queueOnHost).queues, "a host that holds messages holds files too")
        XCTAssertFalse(layout(.queueOnHost).canSteer, "files cannot be steered")
        XCTAssertFalse(layout(.queueOnDevice).canSubmit)
    }

    // MARK: - What a send that went wrong offers

    func testAnUncertainSendSaysASecondCopyMayArrive() {
        func operation(_ kind: ChatOperation.Kind) -> ChatOperation {
            ChatOperation(id: "o", text: "hi", kind: kind, title: "", detail: "", actions: [.sendAgain])
        }
        XCTAssertEqual(operation(.refused).label(for: .sendAgain), "Send again")
        XCTAssertEqual(operation(.uncertain).label(for: .sendAgain), "Send as new message")
        XCTAssertEqual(operation(.needsReview).label(for: .sendAgain), "Send as new message")
    }
}
