@testable import ChatCore
import XCTest

/// What the queue's header says aloud, which row controls the screen holds,
/// and which disabled reasons the composer adds.
final class ChatQueuePresentationTests: XCTestCase {
    private func row(
        _ id: String = "a",
        steer: ChatControl = .enabled,
        failure: String? = nil,
        activity: ChatWaitingMessage.Activity = .waiting
    ) -> ChatWaitingMessage {
        ChatWaitingMessage(id: id, text: id, steer: steer, failure: failure, activity: activity)
    }

    private func composer(
        files: Int = 0, recording: ChatRecordingPhase = .idle, isSubmitting: Bool = false
    ) -> ChatComposerState {
        var composer = ChatComposerState(isSubmitting: isSubmitting, recording: ChatRecordingState(phase: recording))
        composer.attachments.items = (0..<files).map { ChatAttachmentPreview(id: "f\($0)", name: "f", kind: .file) }
        return composer
    }

    func testEditIsHeldByAnythingReturnedTextCouldMixWith() {
        XCTAssertNil(ChatWaitingMessage.editConflict(composer: composer(), hasQuote: false))
        XCTAssertEqual(
            ChatWaitingMessage.editConflict(composer: nil, hasQuote: false), ChatWaitingMessage.answerFirstReason
        )
        for conflicting in [composer(files: 1), composer(recording: .listening), composer(isSubmitting: true)] {
            XCTAssertNotNil(ChatWaitingMessage.editConflict(composer: conflicting, hasQuote: false))
        }
        XCTAssertNotNil(ChatWaitingMessage.editConflict(composer: composer(), hasQuote: true))
    }

    func testARequestHoldsSteerAndEditButNotRemove() {
        let held = row().holding(requestPending: true, editConflict: ChatWaitingMessage.answerFirstReason)
        XCTAssertEqual(held.steer, .disabled(reason: ChatWaitingMessage.answerFirstReason))
        XCTAssertEqual(held.edit, .disabled(reason: ChatWaitingMessage.answerFirstReason))
        XCTAssertEqual(held.remove, .enabled)
    }

    func testAChangeUnderWayHoldsEveryControlAndNothingIsEverOffered() {
        let changing = row(activity: .steering).holding(requestPending: false, editConflict: nil)
        for control in [changing.steer, changing.edit, changing.remove] {
            XCTAssertEqual(control, .disabled(reason: ChatWaitingMessage.changingReason))
        }
        let absent = row(steer: .absent).holding(requestPending: true, editConflict: "No.")
        XCTAssertEqual(absent.steer, .absent)
        let hosts = row(steer: .disabled(reason: "Checking access."))
            .holding(requestPending: true, editConflict: nil)
        XCTAssertEqual(hosts.steer.disabledReason, "Checking access.", "the host's reason stays")
    }

    func testOnlyAChangeIsAnnouncedAndOnlyOnce() {
        let empty = ChatWaitingSummary(waiting: [])
        let one = ChatWaitingSummary(waiting: [row()])
        let failed = ChatWaitingSummary(waiting: [row(failure: "No.")])
        let steering = ChatWaitingSummary(waiting: [row()], pendingSteers: [ChatPendingSteer(id: "op")])
        XCTAssertEqual(one.announcement(after: empty), "1 queued")
        XCTAssertNil(one.announcement(after: one), "a redraw says nothing")
        XCTAssertEqual(failed.announcement(after: one), "A queued message could not be changed.")
        XCTAssertNil(failed.announcement(after: failed))
        XCTAssertEqual(steering.announcement(after: one), "Steering…")
        XCTAssertNil(one.announcement(after: steering))
        XCTAssertEqual(empty.announcement(after: one), "Nothing queued")
        XCTAssertEqual(failed.problemLabel, "1 change failed")
    }

    func testEachDisabledReasonIsSaidOnce() {
        let turn = ChatTurnControls(
            turnID: "t", cancel: .disabled(reason: "Stopping."), steer: .disabled(reason: "Checking access.")
        )
        let held = ChatComposerLayout(
            draft: "Later",
            composer: ChatComposerState(submit: ChatSubmitControl(mode: .queueOnHost)),
            turn: turn
        )
        XCTAssertEqual(held.explanations(), ["Steer: Checking access.", "Stop: Stopping."])
        XCTAssertEqual(held.explanations(alreadySaid: ["Stopping."]), ["Steer: Checking access."])

        let off = ChatComposerLayout(
            draft: "Later",
            composer: ChatComposerState(
                submit: ChatSubmitControl(mode: .queueOnHost, message: .disabled(reason: "Offline."))
            ),
            turn: ChatTurnControls(turnID: "t", steer: .enabled)
        )
        XCTAssertEqual(off.explanations(), ["Offline."], "Steer is off for the same reason")
        XCTAssertEqual(off.explanations(alreadySaid: ["Offline."]), [])
    }
}
