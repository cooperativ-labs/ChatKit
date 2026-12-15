import XCTest
import UIKit

/// Real taps on ChatKit alone. The gallery's log lists every intent the host
/// app heard, so "one intent per tap" is read rather than assumed.
final class GalleryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func open(_ scenario: String, _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-scenario", scenario, "-controls"] + extra
        app.launch()
        XCTAssertTrue(element("host.log").waitForExistence(timeout: 20))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Selectable prose is a text view, so it is found by what it says
    /// whatever kind of element says it.
    private func text(_ words: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", words)).allElementsBoundByIndex.last
            ?? app.staticTexts[words]
    }

    /// In the part of the screen the composer and the keyboard leave clear.
    private func isAboveTheComposer(_ words: String) -> Bool {
        let row = text(words), field = element("conversation.composer.field")
        guard row.exists, field.exists else { return false }
        return row.frame.maxY <= field.frame.minY && row.frame.minY >= element("host.draft").frame.maxY
    }

    private var log: [String] {
        let text = element("host.log").label
        return text == "no intents" ? [] : text.components(separatedBy: " | ")
    }

    private var draft: String { String(element("host.draft").label.dropFirst("draft: ".count)) }

    private func happen(_ event: String) {
        let button = element("host." + event)
        let row = app.scrollViews.firstMatch
        for _ in 0..<6 where !button.isHittable { row.swipeLeft(velocity: .slow) }
        button.tap()
        for _ in 0..<3 { row.swipeRight(velocity: .fast) }
    }

    private func type(_ text: String) {
        let field = element("conversation.composer.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
    }

    private func waitFor(_ what: String, _ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, what)
    }

    // MARK: - One intent per tap

    func testActivityFailureInspectionSurvivesAStatusCorrection() {
        open("activity")
        let disclosure = element("conversation.activity.disclosure")
        let failures = element("conversation.activity.failures")
        XCTAssertTrue(disclosure.label.contains("1 running"))
        XCTAssertTrue(disclosure.label.contains("1 failed"))
        XCTAssertEqual(failures.label, "Show 1 failed operation")
        XCTAssertFalse(app.staticTexts["Running command detail"].exists)
        failures.tap()
        XCTAssertTrue(app.staticTexts["Failed call detail"].exists)
        XCTAssertFalse(app.staticTexts["Running command detail"].exists)

        element("host.correctActivity").tap()
        XCTAssertTrue(app.staticTexts["No failed operations"].exists)
        element("conversation.activity.all").tap()
        XCTAssertTrue(app.staticTexts["Running command detail"].exists)
        XCTAssertTrue(app.staticTexts["Failed call detail"].exists)
        XCTAssertTrue(element("conversation.jumpToLatest").exists)

        disclosure.tap()
        XCTAssertFalse(app.staticTexts["Running command detail"].exists)
        disclosure.tap()
        XCTAssertTrue(app.staticTexts["Running command detail"].exists)
    }

    func testActivityFindsLateFailuresAndOffersMoreOrderedDetail() {
        open("activityLong")
        element("conversation.activity.failures").tap()
        XCTAssertTrue(app.staticTexts["Call 35 detail"].exists)
        element("conversation.activity.all").tap()
        XCTAssertTrue(app.staticTexts["Call 1 detail"].exists)
        XCTAssertFalse(app.staticTexts["Call 35 detail"].exists)
        let more = element("conversation.activity.more")
        let transcript = element("conversation.transcript")
        for _ in 0..<6 where !more.isHittable { transcript.swipeUp() }
        more.tap()
        XCTAssertTrue(app.staticTexts["Call 35 detail"].exists)
        XCTAssertFalse(more.exists)
    }

    func testATapSendsOnceAndADoubleTapDoesNotSendTwice() {
        open("idle")
        type("Hello")
        element("conversation.composer.send").doubleTap()
        waitFor("sent") { self.log == ["send(Hello;)"] }
        XCTAssertEqual(draft, "")
    }

    func testFilesAloneGoOutOnce() {
        open("files")
        element("conversation.composer.send").tap()
        waitFor("sent") { self.log == ["send(;image,file)"] }
        XCTAssertFalse(element("conversation.composer.attachments").exists)
    }

    func testABusyHostQueuesAndSteersOnceEach() {
        open("working")
        type("Later")
        element("conversation.composer.send").tap()
        waitFor("queued") { self.log == ["queue(Later;)"] }
        XCTAssertTrue(element("conversation.queued.message").waitForExistence(timeout: 5))

        type("Now")
        element("conversation.composer.steer").tap()
        waitFor("steered") { self.log.last == "steer(Now;turn-1)" }
        XCTAssertEqual(log.count, 2)

        element("conversation.queued.edit").tap()
        waitFor("edited") { self.draft == "Later" }
        XCTAssertFalse(element("conversation.queued.message").exists)
        XCTAssertEqual(log.count, 3)
    }

    func testAnUnconfirmedSendGoesAgainOnlyWhenAsked() {
        open("unconfirmed")
        let again = element("conversation.operation.sendAgain")
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertEqual(again.label, "Send as new message")
        XCTAssertEqual(log, [])
        again.tap()
        waitFor("sent again") { self.log.count == 1 }
        XCTAssertFalse(again.exists)
    }

    func testStopIsAskedForOnce() {
        open("working")
        element("conversation.stopTurn").tap()
        waitFor("stopped") { self.log.count == 1 }
        XCTAssertFalse(element("conversation.stopTurn").exists)
    }

    // MARK: - Requests

    func testARequestSettledElsewhereGivesBackTheExactDraftAndSendsNothing() {
        open("files")
        type("Half a thought")
        happen("ask")
        XCTAssertTrue(element("conversation.request.controls").waitForExistence(timeout: 5))
        XCTAssertFalse(element("conversation.composer.field").exists, "one answer area")
        happen("askNext")
        XCTAssertTrue(text("May I run the second command?").waitForExistence(timeout: 5))
        XCTAssertFalse(element("conversation.composer.field").exists)
        happen("settle")
        let field = element("conversation.composer.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Half a thought")
        XCTAssertEqual(draft, "Half a thought")
        XCTAssertTrue(element("conversation.composer.attachments").exists)
        XCTAssertEqual(log, [])
    }

    func testARefusedAnswerGoesAgainOnlyOnAnotherTap() {
        open("idle")
        happen("ask")
        let allow = element("conversation.request.option.allow")
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        allow.tap()
        waitFor("answered") { self.log.count == 1 }
        happen("refuse")
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        XCTAssertEqual(log.count, 1, "no automatic retry")
        allow.tap()
        waitFor("answered again") { self.log.count == 2 }
    }

    func testAnUnsupportedFormOffersTheFallbackAndDecline() {
        open("unsupportedForm")
        XCTAssertTrue(element("conversation.request.fallback").waitForExistence(timeout: 5))
        XCTAssertTrue(element("conversation.request.option.decline").isEnabled)
        let submit = element("conversation.request.option.submit")
        XCTAssertFalse(submit.exists && submit.isEnabled)
    }

    // MARK: - Dictation

    func testARequestThatInterruptsDictationKeepsTheWords() {
        open("idle")
        element("conversation.composer.dictate").tap()
        XCTAssertTrue(element("conversation.composer.recordBar").waitForExistence(timeout: 5))
        happen("ask")
        XCTAssertTrue(element("conversation.request.controls").waitForExistence(timeout: 5))
        happen("settle")
        waitFor("draft kept") { self.draft == "dictated" }
        XCTAssertFalse(log.contains { $0.hasPrefix("send") || $0.hasPrefix("queue") })
    }

    // MARK: - The transcript

    func testTheReaderFollowsTheNewestRowUntilTheyScrollAway() {
        open("long")
        for _ in 0..<3 { happen("append") }
        waitFor("follows new rows") { self.isAboveTheComposer("Reply 3") }

        app.swipeDown(velocity: .fast)
        let jump = element("conversation.jumpToLatest")
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        happen("append")
        XCTAssertTrue(jump.exists, "new activity leaves the reader where they are")
        jump.tap()
        waitFor("back at the end") { self.isAboveTheComposer("Reply 4") }
        XCTAssertFalse(jump.exists)
    }

    func testAReplyThatGrowsInPlaceIsFollowed() {
        open("long")
        for _ in 0..<4 { happen("stream") }
        waitFor("the end of the reply is in view") {
            self.isAboveTheComposer("Streamed end")
        }
        XCTAssertFalse(element("conversation.jumpToLatest").exists)
    }

    func testTheNewestRowStaysClearOfTheKeyboard() {
        open("long")
        happen("append")
        type("Hi")
        waitFor("above the keyboard") { self.isAboveTheComposer("Reply 1") }
        XCTAssertFalse(element("conversation.jumpToLatest").exists)
    }

    func testTheNewestRowStaysClearOfAQueuedMessage() {
        open("working")
        happen("append")
        happen("append")
        type("Later")
        element("conversation.composer.send").tap()
        let queued = element("conversation.queued.message")
        XCTAssertTrue(queued.waitForExistence(timeout: 5))
        waitFor("above the queued message") {
            let row = self.text("Reply 2")
            return row.exists && row.frame.maxY <= queued.frame.minY
        }
    }

    func testARequestDoesNotCoverTheRowItBelongsTo() {
        open("long")
        happen("ask")
        let controls = element("conversation.request.controls"), marker = element("conversation.request.marker")
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        // The two touch, and their edges round to different pixels.
        waitFor("marker above the controls") { marker.exists && marker.frame.maxY <= controls.frame.minY + 1 }
    }

    func testLoadingEarlierMessagesKeepsTheReadersPlace() {
        open("long")
        let load = app.buttons["Load earlier messages"]
        for _ in 0..<12 where !load.isHittable { app.swipeDown(velocity: .fast) }
        load.tap()
        waitFor("loaded once") { self.log == ["loadOlder"] }
        waitFor("the old first rows are still here") { self.text("Reply to 1").exists }
        XCTAssertFalse(text("Older question 0").exists, "not thrown to the top of the new page")
    }

    // MARK: - Access and session changes

    func testLosingAccessRemovesWhatWasSaid() {
        open("idle")
        type("Secret")
        happen("loseAccess")
        XCTAssertTrue(element("conversation.readOnly").waitForExistence(timeout: 5))
        XCTAssertFalse(text("Result").exists)
        XCTAssertFalse(element("conversation.composer.field").exists)
        XCTAssertEqual(log, [])
    }

    func testAnotherConversationStartsWithItsOwnDraft() {
        open("idle")
        type("For the first")
        happen("switchChat")
        waitFor("cleared") { self.draft == "" }
        type("Second")
        element("conversation.composer.send").tap()
        waitFor("sent") { self.log == ["send(Second;)"] }
    }

    // MARK: - Quoting

    private var quote: String { String(element("host.quote").label.dropFirst("quote: ".count)) }

    /// One drawn line of a selectable text view. The view's own element
    /// has no frame; each of its lines does.
    private func line(_ words: String) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    private var askAboutThis: XCUIElement { app.menuItems["Ask about this"].firstMatch }

    private func point(_ element: XCUIElement, x: CGFloat) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: element.frame.height / 2))
    }

    private static let bodyFont = UIFont.preferredFont(forTextStyle: .body)

    private func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: Self.bodyFont]).width
    }

    /// Double-taps a word, then drags its handles sideways to the given
    /// points, as a reader would. Automation cannot drag a handle onto
    /// another line, so each selection stays on one.
    private func select(
        in element: XCUIElement, word: CGFloat, start: (CGFloat, CGFloat)?, end: (CGFloat, CGFloat)?
    ) {
        point(element, x: word).doubleTap()
        if let start { point(element, x: start.0).press(forDuration: 0.6, thenDragTo: point(element, x: start.1)) }
        if let end { point(element, x: end.0).press(forDuration: 0.6, thenDragTo: point(element, x: end.1)) }
    }

    /// All of "    let count = 2", its indentation included.
    private func selectIndentedCode() {
        let code = line("    let count = 2")
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        let column = code.frame.width / 17
        select(in: code, word: 5.5 * column, start: (4 * column, 0), end: (7 * column, 17 * column))
    }

    /// The whole first paragraph, link and emoji included.
    private func selectProse() {
        let prose = line("Results look good")
        XCTAssertTrue(prose.waitForExistence(timeout: 5))
        select(in: prose, word: width("Results") / 2, start: nil, end: (width("Results"), prose.frame.width - 1))
    }

    private func ask() {
        XCTAssertTrue(askAboutThis.waitForExistence(timeout: 5))
        askAboutThis.tap()
    }

    private func stageCode() {
        selectIndentedCode()
        ask()
        waitFor("staged") { self.quote == "    let count = 2" }
    }

    func testAQuotedCodeLineIsSentAsExactlyTheFramedExcerptAndQuestion() {
        open("quoting")
        stageCode()
        XCTAssertTrue(element("conversation.composer.quote").exists)
        XCTAssertEqual(draft, "", "staging does not touch the draft")
        XCTAssertEqual(log, [], "staging sends nothing")
        waitFor("the field has the keyboard") { self.app.keyboards.count > 0 }
        element("conversation.composer.field").typeText("Why two?")
        element("conversation.composer.send").tap()
        waitFor("sent once") { self.log == ["send(Quoted excerpt\\n>     let count = 2\\n\\nWhy two?;)"] }
        XCTAssertEqual(draft, "")
        XCTAssertEqual(quote, "")
        XCTAssertFalse(element("conversation.composer.quote").exists)
    }

    func testAProseSelectionKeepsTheLinkLabelAndEmojiButNotTheLink() {
        open("quoting")
        selectProse()
        ask()
        waitFor("staged") { self.quote == "Results look good 🚀, see the guide." }
        XCTAssertFalse(quote.contains("SENTINEL"))
    }

    func testOnlyTheAgentsRepliesOfferAQuote() {
        open("quoting")
        let prompt = line("Explain the")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        point(prompt, x: prompt.frame.width - 10).doubleTap()
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5), "the system menu stays")
        XCTAssertFalse(askAboutThis.exists)
    }

    func testAHostThatDoesNotOptInKeepsTheSystemMenuAlone() {
        open("idle")
        let reply = line("It passes")
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        point(reply, x: 10).doubleTap()
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(askAboutThis.exists)
    }

    func testRemovingTheQuoteLeavesTheQuestionAndANewSelectionReplacesIt() {
        open("quoting")
        stageCode()
        element("conversation.composer.field").typeText("Keep me")
        element("conversation.composer.quote.remove").tap()
        waitFor("removed") { self.quote == "" }
        XCTAssertEqual(draft, "Keep me")
        XCTAssertEqual(element("conversation.composer.field").value as? String, "Keep me")

        stageCode()
        selectProse()
        ask()
        waitFor("replaced") { self.quote.hasPrefix("Results look good") }
        XCTAssertEqual(draft, "Keep me")
        XCTAssertEqual(log, [])
    }

    func testARequestHidesTheActionAndGivesBackTheQuoteAndQuestion() {
        open("quoting")
        stageCode()
        element("conversation.composer.field").typeText("Half")
        happen("ask")
        XCTAssertTrue(element("conversation.request.controls").waitForExistence(timeout: 5))
        XCTAssertFalse(element("conversation.composer.quote").exists)
        let prose = line("Results look good")
        point(prose, x: 10).doubleTap()
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(askAboutThis.exists, "no quote while a request has the footer")
        happen("settle")
        XCTAssertTrue(element("conversation.composer.quote").waitForExistence(timeout: 5))
        XCTAssertEqual(quote, "    let count = 2")
        XCTAssertEqual(draft, "Half")
        XCTAssertEqual(log, [])
    }

    func testAStreamedReplyAndAStoppedTurnLeaveTheStagedQuoteAlone() {
        open("quoting")
        stageCode()
        happen("stream")
        happen("startTurn")
        type("Why?")
        XCTAssertTrue(element("conversation.composer.quoteNotice").waitForExistence(timeout: 5))
        XCTAssertFalse(element("conversation.composer.send").isEnabled, "a quote is never queued")
        XCTAssertFalse(element("conversation.composer.steer").exists, "nor steered")
        element("conversation.stopTurn").tap()
        waitFor("stopped") { self.log == ["cancelTurn(turnID: Optional(\"turn-1\"))"] }
        XCTAssertEqual(quote, "    let count = 2")
        XCTAssertTrue(element("conversation.composer.send").isEnabled)
        element("conversation.composer.send").tap()
        waitFor("sent") { self.log.last == "send(Quoted excerpt\\n>     let count = 2\\n\\nWhy?;)" }
    }

    func testAMenuOverTextThatChangedQuotesNothing() {
        open("quoting")
        happen("growLater")
        let item = line("•\tSecond")
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        point(item, x: width("•") + 6 + width("Second") / 2).doubleTap()
        XCTAssertTrue(askAboutThis.waitForExistence(timeout: 5))
        waitFor("the block grew") { self.line("•\tSecond item more").exists }
        if askAboutThis.exists { askAboutThis.tap() }
        XCTAssertEqual(quote, "", "the reader selects again")
        XCTAssertFalse(element("conversation.composer.quote").exists)
        XCTAssertEqual(log, [])
    }

    func testAnotherConversationNeverReceivesTheQuote() {
        open("quoting")
        stageCode()
        happen("switchChat")
        waitFor("dropped") { self.quote == "" }
        XCTAssertFalse(element("conversation.composer.quote").exists)
        type("Fresh")
        element("conversation.composer.send").tap()
        waitFor("sent plain") { self.log == ["send(Fresh;)"] }
    }

    func testQuotingAnEarlierReplyLeavesTheReaderWhereTheyAre() {
        open("quoting")
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        let older = line("Reply to 2")
        for _ in 0..<6 where !older.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(older.isHittable)
        point(older, x: 10).doubleTap()
        ask()
        waitFor("staged") { self.quote == "Reply" }
        XCTAssertTrue(element("conversation.jumpToLatest").exists, "not pulled to the newest row")
        XCTAssertTrue(older.isHittable)
    }

    // MARK: - The queue

    private var header: XCUIElement { element("conversation.queued.header") }

    private func count(_ id: String) -> Int {
        app.descendants(matching: .any).matching(identifier: id).count
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testNothingWaitingShowsNoQueue() {
        open("working")
        XCTAssertTrue(element("conversation.composer.field").waitForExistence(timeout: 5))
        XCTAssertFalse(header.exists)
        XCTAssertFalse(element("conversation.composer.timingHint").exists, "nothing to queue yet")
        attach("queue-empty")
    }

    func testQueueAndSteerSayWhenTheyTakeEffect() {
        open("working")
        type("Later")
        let send = element("conversation.composer.send"), steer = element("conversation.composer.steer")
        XCTAssertEqual(send.label, "Queue message")
        XCTAssertEqual(
            element("conversation.composer.timingHint").label,
            "Queue waits for the next turn. Steer updates this one."
        )
        XCTAssertTrue(steer.isEnabled)
        XCTAssertTrue(element("conversation.stopTurn").isEnabled)
        attach("queue-and-steer")
        send.tap()
        waitFor("queued") { self.log == ["queue(Later;)"] }
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.label.hasPrefix("1 queued · On host"), header.label)
        XCTAssertEqual(header.value as? String, "Expanded", "a queue starts open")
    }

    func testFoldingAndRedrawingTheQueueSendNothing() {
        open("queueMany")
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.label.hasPrefix("4 queued · On host"), header.label)
        XCTAssertTrue(header.label.contains("1 change failed"), header.label)
        attach("queue-many")
        header.tap()
        waitFor("folded") { self.header.value as? String == "Collapsed" }
        XCTAssertTrue(header.label.contains("Next up · Run the tests next"), header.label)
        XCTAssertTrue(header.label.contains("1 change failed"), "a failure stays in sight")
        XCTAssertFalse(element("conversation.queued.message").exists)
        attach("queue-folded")
        happen("stream")
        happen("append")
        XCTAssertEqual(header.value as? String, "Collapsed", "a redraw leaves it folded")
        happen("ask")
        XCTAssertTrue(element("conversation.request.controls").waitForExistence(timeout: 5))
        XCTAssertEqual(header.value as? String, "Collapsed", "so does a request")
        header.tap()
        waitFor("opened") { self.header.value as? String == "Expanded" }
        XCTAssertEqual(log, [])
    }

    func testAnotherConversationStartsWithItsQueueOpen() {
        open("queueOne")
        header.tap()
        waitFor("folded") { self.header.value as? String == "Collapsed" }
        happen("switchChat")
        XCTAssertFalse(header.exists)
        happen("startTurn")
        type("Next")
        element("conversation.composer.send").tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.value as? String, "Expanded")
    }

    func testEditAsksBeforeAddingToADraftAndCancelDoesNothing() {
        open("queueOne")
        type("Include the logs")
        element("conversation.queued.edit").tap()
        let alert = app.alerts["Add to the end of your draft?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["Sending it again puts it last."].exists)
        attach("edit-confirmation")
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(draft, "Include the logs")
        XCTAssertEqual(log, [])

        element("conversation.queued.edit").tap()
        alert.buttons["Add to draft"].tap()
        waitFor("appended once, after a blank line") { self.draft == "Include the logs\n\nRun the tests next" }
        XCTAssertEqual(log, ["editWaiting(messageID: \"first\")"])
        XCTAssertFalse(header.exists)
    }

    func testFirstEditTapAfterTypingWorksInScrollingQueue() {
        open("queueMany")
        typeWithSoftwareKeyboard()
        element("conversation.queued.edit").tap()

        let alert = app.alerts["Add to the end of your draft?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertEqual(log, [])
        XCTAssertEqual(draft, "I")
        alert.buttons["Add to draft"].tap()
        waitFor("edited once") { self.log == ["editWaiting(messageID: \"first\")"] }
        XCTAssertEqual(draft, "I\n\nRun the tests next")
        XCTAssertTrue(header.label.hasPrefix("3 queued"), header.label)
    }

    func testAnEditTapAfterScrollingKeepsTheDraft() {
        open("queueMany")
        typeWithSoftwareKeyboard()

        let queue = app.otherElements["conversation.queued"].scrollViews.firstMatch
        let second = text("Summarize failures")
        let originalPosition = second.frame.minY - queue.frame.minY
        queue.swipeUp(velocity: .slow)
        XCTAssertLessThan(second.frame.minY - queue.frame.minY, originalPosition)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        XCTAssertLessThan(keyboard.frame.minY, app.frame.maxY)
        XCTAssertEqual(draft, "I")
        XCTAssertEqual(log, [])

        queue.buttons.matching(identifier: "conversation.queued.edit").element(boundBy: 1).tap()
        let alert = app.alerts["Add to the end of your draft?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Add to draft"].tap()
        waitFor("edited the second row once") { self.log == ["editWaiting(messageID: \"second\")"] }
        XCTAssertEqual(draft, "I\n\nSummarize failures")
    }

    private func typeWithSoftwareKeyboard() {
        let field = element("conversation.composer.field")
        let keyboard = app.keyboards.firstMatch
        field.tap()
        waitFor("software keyboard is on screen") {
            keyboard.exists && keyboard.frame.minY < self.app.frame.maxY
        }
        keyboard.keys["I"].tap()
    }

    func testAnAgreementIsWithdrawnWhenItsMessageHasLeft() {
        open("queueOne")
        type("Mine")
        happen("flushLater")
        element("conversation.queued.edit").tap()
        let alert = app.alerts["Add to the end of your draft?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        waitFor("withdrawn") { !alert.exists }
        XCTAssertFalse(header.exists, "because its message left")
        XCTAssertEqual(draft, "Mine")
        XCTAssertEqual(log, [])
    }

    func testStagedFilesHoldEditAndSayWhy() {
        open("queueOne")
        XCTAssertTrue(element("conversation.queued.edit").isEnabled)
        open("waitingHere")
        XCTAssertFalse(element("conversation.composer.send").isEnabled)
        XCTAssertEqual(element("conversation.composer.send").label, "Queue message")
        XCTAssertTrue(element("conversation.composer.reason").exists)
        XCTAssertFalse(element("conversation.composer.steer").exists)
        attach("files-cannot-wait")
    }

    func testEachRowActionIsAskedForOnce() {
        open("queueMany")
        element("conversation.queued.steer").tap()
        waitFor("steered") { self.log == ["steerWaiting(messageID: \"first\", turnID: \"turn-1\")"] }
        element("conversation.queued.remove").tap()
        waitFor("removed") { self.log.count == 2 }
        XCTAssertTrue(header.label.hasPrefix("2 queued"), header.label)
    }

    func testAPendingSteerIsShownApartAndNotCounted() {
        open("steering")
        let steer = element("conversation.queued.pendingSteer")
        XCTAssertTrue(steer.waitForExistence(timeout: 5))
        XCTAssertEqual(steer.label, "Steering…")
        XCTAssertTrue(header.label.hasPrefix("1 queued"), header.label)
        attach("pending-steer")
        header.tap()
        XCTAssertTrue(steer.exists, "folding the queue keeps it in sight")
        XCTAssertEqual(log, [])
    }

    func testAHeldSteerStaysDrawnAndSaysWhy() {
        open("steerHeld")
        type("Now")
        let steer = element("conversation.composer.steer")
        XCTAssertTrue(steer.exists)
        XCTAssertFalse(steer.isEnabled)
        XCTAssertEqual(element("conversation.composer.reason").label, "Steer: Checking access.")
        XCTAssertFalse(element("conversation.queued.steer").isEnabled)
        XCTAssertEqual(element("conversation.queued.reason").label, "Checking access.")
        XCTAssertTrue(element("conversation.stopTurn").isEnabled, "Stop does not depend on Steer")
        attach("steer-held")
    }

    func testARequestKeepsTheQueueAndHoldsWhatWouldChangeTheDraft() {
        open("queueRequest")
        XCTAssertTrue(element("conversation.request.controls").waitForExistence(timeout: 5))
        XCTAssertFalse(element("conversation.composer.field").exists)
        XCTAssertTrue(header.label.hasPrefix("2 queued"), header.label)
        XCTAssertFalse(element("conversation.queued.edit").isEnabled)
        XCTAssertFalse(element("conversation.queued.steer").isEnabled)
        XCTAssertTrue(element("conversation.queued.remove").isEnabled)
        XCTAssertEqual(element("conversation.queued.reason").label, "Answer the request first.")
        XCTAssertTrue(element("conversation.stopTurn").isHittable)
        attach("request-takeover")
    }

    /// The narrowest phone, the largest size the controls follow and past it,
    /// in the system's faces and a host app's own.
    func testControlsWrapWithoutShrinkingAtNarrowWidthsAndLargeText() {
        for (name, size, theme) in [
            ("narrow", "UICTContentSizeCategoryL", "system"),
            ("narrow-large", "UICTContentSizeCategoryAccessibilityL", "system"),
            ("narrow-custom", "UICTContentSizeCategoryL", "custom"),
            ("narrow-large-custom", "UICTContentSizeCategoryAccessibilityXXXL", "custom"),
        ] {
            open("queueOne", ["-width", "320", "-theme", theme, "-UIPreferredContentSizeCategoryName", size])
            type("Later")
            let field = element("conversation.composer.field").frame
            let keyboard = app.keyboards.firstMatch
            let bottom = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
            for id in ["composer.send", "composer.steer", "composer.dictate", "composer.more", "stopTurn"] {
                let button = element("conversation." + id)
                XCTAssertTrue(button.isHittable, "\(id) \(name)")
                XCTAssertLessThanOrEqual(button.frame.maxY, bottom, "\(id) \(name) is above the keyboard")
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.5, "\(id) \(name)")
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.5, "\(id) \(name)")
                XCTAssertGreaterThanOrEqual(button.frame.minX, field.minX - 24, "\(id) \(name)")
                XCTAssertLessThanOrEqual(button.frame.maxX, field.maxX + 24, "\(id) \(name)")
            }
            XCTAssertGreaterThanOrEqual(header.frame.height, 43.5, name)
            attach(name)
        }
    }

    /// At the largest sizes the keyboard leaves no room for the list.
    func testAtLargeTextTheHeaderPutsTheKeyboardAwayToShowTheQueue() {
        open("queueOne", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        type("Later")
        waitFor("folded for want of room") { self.header.value as? String == "Collapsed" }
        XCTAssertFalse(element("conversation.queued.message").exists)
        header.tap()
        waitFor("opened") { self.header.value as? String == "Expanded" }
        XCTAssertTrue(element("conversation.queued.message").exists)
        XCTAssertEqual(draft, "Later")
        XCTAssertEqual(log, [])
    }

    func testTheQueuePassesTheAccessibilityAudit() throws {
        for scenario in ["queueMany", "steering", "queueRequest"] {
            open(scenario)
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait]) { issue in
                // This audits the queue. The gallery's own yellow host strip
                // is not ChatKit's and the system draws a scroll view's indicator.
                guard let element = issue.element else { return false }
                return element.identifier.hasPrefix("host.") || element.label.contains("scroll bar")
            }
        }
    }

    func testCodeCopyHasAnAccessibleHitRegion() throws {
        open("idle")
        let copy = element("conversation.code.copy")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(copy.isHittable)
        XCTAssertGreaterThanOrEqual(copy.frame.width, 44)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        try app.performAccessibilityAudit(for: [.hitRegion]) { issue in
            guard let element = issue.element else { return false }
            return element.identifier.hasPrefix("host.") || element.label.contains("scroll bar")
        }
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")
    }
}
