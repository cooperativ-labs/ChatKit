@testable import ChatCore
import XCTest

/// A request from the moment it takes the composer's place until it gives it
/// back. The host app owns the draft, so each step checks that nothing here
/// asks it to send or change one.
final class ChatRequestTests: XCTestCase {
    private let composer = ChatComposerState(
        submit: ChatSubmitControl(mode: .queueOnHost),
        attachments: ChatAttachmentTray(items: [ChatAttachmentPreview(id: "file", name: "a.png", kind: .image)])
    )

    private func request(
        _ id: String, kind: ChatRequestKind = .tool, awaiting: Bool = true,
        options: [ChatRequestOption] = [ChatRequestOption(id: "allow", label: "Allow once")]
    ) -> ChatRequest {
        ChatRequest(
            id: "row-" + id, requestID: id, kind: kind, prompt: "Continue?",
            isAwaitingAnswer: awaiting, answering: .enabled, options: options
        )
    }

    private func snapshot(_ requests: [ChatRequest], input: ChatInput? = nil) -> ChatSnapshot {
        ChatSnapshot(conversationID: "c", phase: .awaitingAnswer, turns: [
            ChatTurn(id: "u", prompt: ChatMessage(id: "u", role: .user, text: "go"), entries: requests.map(ChatEntry.request)),
        ], input: input ?? .composer(composer))
    }

    // MARK: - Scenarios

    func testARequestAnsweredElsewhereGivesTheSameComposerBack() {
        var asked = request("one")
        XCTAssertEqual(snapshot([asked]).footer, .request(asked))
        XCTAssertFalse(snapshot([asked]).shouldFocusOnOpen)

        asked.isAwaitingAnswer = false
        asked.outcome = "Allowed at the terminal"
        XCTAssertEqual(snapshot([asked]).footer, .composer(composer), "staged files and all")
        XCTAssertNil(snapshot([asked]).pendingRequest)
        XCTAssertFalse(asked.offersAnswers)
        XCTAssertNil(asked.answer(choosing: asked.options[0]), "a late tap on a settled request answers nothing")
    }

    func testConsecutiveRequestsKeepTheComposerAwayUntilTheLast() {
        var first = request("one"), second = request("two")
        XCTAssertEqual(snapshot([first]).footer, .request(first))
        first.isAwaitingAnswer = false
        XCTAssertEqual(snapshot([first, second]).footer, .request(second))
        second.isAwaitingAnswer = false
        XCTAssertEqual(snapshot([first, second]).footer, .composer(composer))
    }

    func testAFailedAnswerIsOfferedAgainAndOnlyOnAnotherTap() throws {
        var asked = request("one")
        let option = asked.options[0]
        XCTAssertNotNil(asked.answer(choosing: option))

        for outcome in [ChatAnswerStatus.Outcome.submitting, .submitted] {
            asked.answer = ChatAnswerStatus(choice: "Allow once", outcome: outcome)
            XCTAssertFalse(asked.offersAnswers)
            XCTAssertNil(asked.answer(choosing: option), "a second tap while \(outcome)")
            XCTAssertEqual(snapshot([asked]).footer, .request(asked), "the composer stays away")
        }
        for outcome in [ChatAnswerStatus.Outcome.refused("No."), .uncertain(""), .notSent("")] {
            asked.answer = ChatAnswerStatus(choice: "Allow once", outcome: outcome)
            XCTAssertTrue(asked.offersAnswers)
            XCTAssertNotNil(asked.answer(choosing: option))
            XCTAssertEqual(snapshot([asked]).footer, .request(asked))
            let detail = try XCTUnwrap(asked.answer?.detail)
            XCTAssertFalse(detail.hasPrefix(" "), "no reason leaves no gap")
        }
    }

    func testAFormThatCannotBeShownStaysOffWhileTheRestCanBeChosen() {
        var asked = request("one", kind: .form, options: [
            ChatRequestOption(id: "submit", label: "Submit", needs: .form), ChatRequestOption(id: "decline", label: "Decline"),
        ])
        asked.fallback = "Complete this form at the terminal."
        var partial = ChatFormDraft()
        partial.set(.text("x"), for: ChatFormField(id: "name", label: "Name", kind: .text))
        XCTAssertNil(asked.answer(choosing: asked.options[0], form: partial), "never a partial answer")
        XCTAssertNotNil(asked.answer(choosing: asked.options[1]))
    }

    func testAReaderKeepsTheReasonWhateverIsPending() {
        let reason = ChatNotice(id: "read", kind: .readOnly, title: "View only")
        XCTAssertEqual(snapshot([request("one")], input: .readOnly(reason)).footer, .readOnly(reason))
    }

    func testOffWindowRequestUsesOneFooterAndKeepsItsHistoryPosition() {
        let asked = request("one")
        var chat = snapshot([asked])
        XCTAssertNil(chat.offWindowPendingRequest, "existing hosts opt in")
        chat.offWindowPendingRequest = asked
        let originalTurns = chat.turns

        chat.paging.hasNewer = true
        chat.turns = snapshot([]).turns
        XCTAssertEqual(chat.footer, .request(asked))
        XCTAssertFalse(chat.shouldFocusOnOpen)
        XCTAssertNil(chat.rowID(containing: asked.id))

        chat.offWindowPendingRequest?.answer = ChatAnswerStatus(choice: "Allow once", outcome: .submitting)
        XCTAssertFalse(chat.pendingRequest?.offersAnswers ?? true)
        chat.offWindowPendingRequest?.answer = ChatAnswerStatus(choice: "Allow once", outcome: .refused("Try again"))
        XCTAssertTrue(chat.pendingRequest?.offersAnswers ?? false)

        chat.turns = originalTurns
        XCTAssertEqual(chat.footer, .request(asked), "the rendered active row wins")
        XCTAssertEqual(chat.rowID(containing: asked.id), asked.id)
        XCTAssertEqual(chat.turns, originalTurns)
    }

    func testOffWindowRequestHonorsReplacementSettlementAndHostGates() {
        let first = request("one")
        var second = request("two")
        var chat = snapshot([])
        chat.offWindowPendingRequest = first
        XCTAssertEqual(chat.pendingRequest?.requestID, first.requestID)

        second.answering = .disabled(reason: "Reconnecting")
        chat.offWindowPendingRequest = second
        XCTAssertEqual(chat.footer, .request(second))
        XCTAssertNil(chat.pendingRequest?.answer(choosing: second.options[0]))
        let reason = ChatNotice(id: "read", kind: .readOnly, title: "View only")
        chat.input = .readOnly(reason)
        XCTAssertEqual(chat.footer, .readOnly(reason))

        chat.input = .composer(composer)
        var settled = second
        settled.isAwaitingAnswer = false
        chat.turns = snapshot([settled]).turns
        XCTAssertEqual(chat.footer, .composer(composer), "a visible settlement supersedes a stale fallback")
        chat.turns = []
        chat.offWindowPendingRequest = settled
        XCTAssertNil(chat.pendingRequest)
        chat.offWindowPendingRequest = nil
        XCTAssertEqual(chat.footer, .composer(composer))
        XCTAssertNil(ChatSnapshot.accessLost(conversationID: chat.conversationID, reason: reason).offWindowPendingRequest)
    }

    func testLosingAccessLeavesNothingThatWasSaid() {
        let reason = ChatNotice(id: "gone", kind: .readOnly, title: "Access was removed")
        let lost = ChatSnapshot.accessLost(conversationID: "c", reason: reason)
        XCTAssertEqual(lost, ChatSnapshot(conversationID: "c", phase: .unavailable, input: .readOnly(reason)))
        XCTAssertTrue(lost.turns.isEmpty && lost.waiting.isEmpty && lost.operations.isEmpty)
        XCTAssertNil(lost.openingContext)
        XCTAssertEqual(lost.footer, .readOnly(reason))
    }

    // MARK: - What an answer needs

    func testAnAnswerNeedsAnEnabledRequestThatOffersThatOption() {
        var asked = request("one")
        let foreign = ChatRequestOption(id: "other", label: "Other")
        XCTAssertNil(asked.answer(choosing: foreign))
        asked.answering = .disabled(reason: "Offline")
        XCTAssertTrue(asked.offersAnswers, "drawn, with the reason")
        XCTAssertNil(asked.answer(choosing: asked.options[0]))
        asked.answering = .absent
        XCTAssertFalse(asked.offersAnswers)
    }

    func testATypedReplyIsTrimmedAndKeptWithinTheHostsLimit() {
        var asked = request("one", options: [ChatRequestOption(id: "reply", label: "Reply", needs: .text)])
        asked.maximumTextBytes = 4
        let option = asked.options[0]
        XCTAssertNil(asked.answer(choosing: option, reply: " \n"))
        XCTAssertNil(asked.answer(choosing: option, reply: "héllo"))
        XCTAssertEqual(
            asked.answer(choosing: option, reply: " hé! ")?.content, .option(id: "reply", text: "hé!"),
            "four bytes, three characters"
        )
    }

    func testEveryQuestionNeedsAnAnswer() {
        var asked = request("one", kind: .question, options: [])
        let first = ChatQuestion(id: "a", text: "A?", options: [.init(label: "Yes")])
        let second = ChatQuestion(id: "b", text: "B?")
        asked.questions = [first, second]
        var draft = ChatQuestionDraft()
        draft.toggle(first.options[0], for: first)
        XCTAssertNil(asked.answer(from: draft))
        draft.setText("Because", for: second)
        XCTAssertEqual(asked.answer(from: draft)?.content, .questions([
            ChatQuestionAnswer(questionID: "a", selected: ["Yes"]),
            ChatQuestionAnswer(questionID: "b", selected: [], custom: "Because"),
        ]))
    }

    // MARK: - Form identity

    func testFieldsAreKeptByIdentifierNotByPositionOrLabel() {
        var name = ChatFormField(id: "name", label: "Value", kind: .text)
        let count = ChatFormField(id: "count", label: "Value", kind: .integer, defaultValue: .integer(3))
        var draft = ChatFormDraft()
        draft.set(.text("Ada"), for: name)
        XCTAssertEqual(draft.text(for: count), "3", "a label shared with another field shares nothing else")
        name.label = "Full name"
        XCTAssertEqual(draft.text(for: name), "Ada")
        XCTAssertEqual(
            draft.submission(for: ChatForm(fields: [count, name])), ["count": .integer(3), "name": .text("Ada")]
        )
        XCTAssertEqual(draft.submission(for: ChatForm(fields: [count])), ["count": .integer(3)], "a field gone from the form is not submitted")
    }

    func testAClearedFieldDoesNotFallBackToItsDefault() {
        let count = ChatFormField(id: "count", label: "Count", kind: .integer, isRequired: true, defaultValue: .integer(3))
        let form = ChatForm(fields: [count])
        var draft = ChatFormDraft()
        XCTAssertEqual(draft.submission(for: form), ["count": .integer(3)])
        draft.set(nil, for: count)
        XCTAssertEqual(draft.text(for: count), "")
        XCTAssertNil(draft.submission(for: form))
        draft.set(.text("7"), for: count)
        XCTAssertEqual(draft.submission(for: form), ["count": .integer(7)])
    }

    func testAFieldRefusesWhatItCannotTake() {
        let cases: [(ChatFormField, ChatFormValue, Bool)] = [
            (ChatFormField(id: "i", label: "", kind: .integer, minimum: 1, maximum: 9), .text("9"), true),
            (ChatFormField(id: "i", label: "", kind: .integer, minimum: 1, maximum: 9), .text("10"), false),
            (ChatFormField(id: "i", label: "", kind: .integer), .text("1.5"), false),
            (ChatFormField(id: "n", label: "", kind: .number), .text("1.5"), true),
            (ChatFormField(id: "n", label: "", kind: .number), .text("inf"), false),
            (ChatFormField(id: "n", label: "", kind: .number), .text("nan"), false),
            (ChatFormField(id: "t", label: "", kind: .text, minimumLength: 2), .text("a"), false),
            (ChatFormField(id: "t", label: "", kind: .text, maximumLength: 2), .text("🙂🙂"), true),
            (ChatFormField(id: "t", label: "", kind: .text, maximumBytes: 4), .text("🙂🙂"), false),
            (ChatFormField(id: "b", label: "", kind: .boolean), .text("true"), false),
            (ChatFormField(id: "c", label: "", kind: .choice, options: [.init(id: "0", label: "A")]), .option(id: "0"), true),
            (ChatFormField(id: "c", label: "", kind: .choice, options: [.init(id: "0", label: "A")]), .option(id: "1"), false),
        ]
        for (field, value, isAccepted) in cases {
            XCTAssertEqual(field.accepted(value) != nil, isAccepted, "\(field.kind) \(value)")
        }
    }
}
