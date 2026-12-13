import XCTest

/// Real taps on ChatKit alone. The gallery's log lists every intent the host
/// app heard, so "one intent per tap" is read rather than assumed.
final class GalleryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func open(_ scenario: String) {
        app = XCUIApplication()
        app.launchArguments = ["-scenario", scenario, "-controls"]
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
}
