import XCTest
import UIKit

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


}
