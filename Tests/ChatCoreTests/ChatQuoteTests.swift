@testable import ChatCore
import XCTest

final class ChatQuoteTests: XCTestCase {
    private func quote(_ text: String) -> ChatQuote {
        ChatQuote(id: "q", conversationID: "c", messageID: "m", text: text)
    }

    /// The UTF-16 range of `part` inside `whole`, as a text view reports it.
    private func range(of part: String, in whole: String) -> NSRange {
        NSRange(whole.range(of: part)!, in: whole)
    }

    // MARK: - The body

    func testTheBodyIsTheProposalsExactBytes() {
        let body = ChatQuoteFormat.body(
            question: "Why is count published here?",
            quote: quote("    let count = 2\n    publish(count)")
        )
        XCTAssertEqual(body, "Quoted excerpt\n>     let count = 2\n>     publish(count)\n\nWhy is count published here?")
        XCTAssertEqual(Array(body.utf8), Array(
            "Quoted excerpt\n>     let count = 2\n>     publish(count)\n\nWhy is count published here?".utf8
        ))
    }

    func testEveryPhysicalLineIsPrefixedIncludingBlankOnes() {
        let body = ChatQuoteFormat.body(question: "Q", excerpt: "a\n\n\tb\r\nc\rd")
        XCTAssertEqual(body, "Quoted excerpt\n> a\n> \n> \tb\n> c\n> d\n\nQ")
    }

    func testTheQuestionLosesOnlyItsOuterWhitespace() {
        let body = ChatQuoteFormat.body(question: "\n  Why  this?\n\n", excerpt: "x")
        XCTAssertEqual(body, "Quoted excerpt\n> x\n\nWhy  this?")
    }

    func testWithoutAQuoteTheTextIsSentAsTyped() {
        XCTAssertEqual(ChatQuoteFormat.body(question: "  hi \n", quote: nil), "  hi \n")
        XCTAssertEqual(ChatOutgoingMessage(text: "  hi ").body, "  hi ")
    }

    func testAnExcerptThatLooksLikeACommandStillStartsWithTheHeader() {
        let body = ChatOutgoingMessage(text: "What does it do?", quote: quote("/compact now")).body
        XCTAssertTrue(body.hasPrefix("Quoted excerpt\n> /compact now"))
    }

    func testEmojiAndCombiningMarksSurviveByteForByte() {
        let excerpt = "👩🏽‍💻 café\u{301} 🇳🇿"
        let body = ChatQuoteFormat.body(question: "?", excerpt: excerpt)
        XCTAssertEqual(body, "Quoted excerpt\n> " + excerpt + "\n\n?")
    }

    func testTheMessageKeepsTheQuestionApartFromTheQuote() {
        let message = ChatOutgoingMessage(text: "Why?", quote: quote("x"))
        XCTAssertEqual(message.text, "Why?")
        XCTAssertEqual(message.quote?.text, "x")
        XCTAssertNotEqual(message, ChatOutgoingMessage(text: "Why?"))
    }

    // MARK: - Capturing a selection

    func testTwoIndentedLinesOfCodeKeepTheirIndentation() {
        let code = "func run() {\n    let count = 2\n    publish(count)\n}"
        let selected = range(of: "    let count = 2\n    publish(count)", in: code)
        XCTAssertEqual(ChatQuote.excerpt(of: code, utf16Range: selected), "    let count = 2\n    publish(count)")
    }

    func testWholeLineSelectionsDropTheirOuterLineBreaksOnly() {
        let code = "a\n\n    b\n\tc\n\nd"
        let selected = range(of: "\n    b\n\tc\n\n", in: code)
        XCTAssertEqual(ChatQuote.excerpt(of: code, utf16Range: selected), "    b\n\tc")
    }

    func testOnlyTheSelectedCharactersAreTaken() {
        // A link's label is what the text view holds; its target is an
        // attribute and never part of the string.
        let prose = "SENTINEL-BEFORE Read the guide now. SENTINEL-AFTER"
        let selected = range(of: "Read the guide", in: prose)
        let excerpt = ChatQuote.excerpt(of: prose, utf16Range: selected)
        XCTAssertEqual(excerpt, "Read the guide")
        XCTAssertFalse(excerpt!.contains("SENTINEL"))
    }

    func testEmojiAreCountedInUTF16AsTheTextViewCountsThem() {
        let text = "ok 👩🏽‍💻 done"
        let selected = range(of: "👩🏽‍💻 done", in: text)
        XCTAssertEqual(selected.location, 3)
        XCTAssertEqual(ChatQuote.excerpt(of: text, utf16Range: selected), "👩🏽‍💻 done")
    }

    func testARangeThatSplitsASurrogatePairIsRefused() {
        let text = "a😀b"
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 2, length: 2)))
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 0, length: 2)))
        XCTAssertEqual(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 1, length: 2)), "😀")
    }

    func testEmptyWhitespaceAndOutOfBoundsRangesAreRefused() {
        let text = "a  \n\t b"
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 0, length: 0)))
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 1, length: 5)))
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: 5, length: 10)))
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: NSNotFound, length: 1)))
        XCTAssertNil(ChatQuote.excerpt(of: text, utf16Range: NSRange(location: -1, length: 2)))
    }

    func testListMarkersAreKeptAsDrawn() {
        // A list is one text view: each marker and its tab lead the item.
        let list = "1.\tOpen the project.\n2.\tBuild it."
        XCTAssertEqual(ChatQuote.excerpt(of: list, utf16Range: NSRange(location: 0, length: (list as NSString).length)), list)
    }

    // MARK: - Limits and eligibility

    private let on = ChatQuoting(control: .enabled)

    func testQuotingIsOffByDefault() {
        let composer = ChatComposerState()
        XCTAssertEqual(composer.quoting.control, .absent)
        XCTAssertEqual(composer.quoting.excerptByteLimit, 2048)
        XCTAssertNil(composer.quoting.messageByteLimit)
        XCTAssertNotNil(composer.quoting.stagingProblem("x"))
    }

    func testTheExcerptBudgetIsCountedInUTF8() {
        XCTAssertNil(on.stagingProblem(String(repeating: "a", count: 2048)))
        XCTAssertEqual(on.stagingProblem(String(repeating: "a", count: 2049)), .excerptTooLong(bytes: 2049, limit: 2048))
        // 683 three-byte characters are 2049 bytes in 683 characters.
        XCTAssertEqual(on.stagingProblem(String(repeating: "€", count: 683)), .excerptTooLong(bytes: 2049, limit: 2048))
        XCTAssertNil(on.stagingProblem(String(repeating: "€", count: 682)))
    }

    func testADisabledControlSaysWhy() {
        let off = ChatQuoting(control: .disabled(reason: "Not in this chat."))
        XCTAssertEqual(off.stagingProblem("x"), .unavailable("Not in this chat."))
        XCTAssertEqual(off.stagingProblem("x")?.message, "Not in this chat.")
    }

    func testAQuoteAloneIsNotAMessage() {
        XCTAssertEqual(on.sendingProblem(question: "  \n", quote: quote("x"), stagedFileCount: 0, mode: .send), .needsQuestion)
        XCTAssertNil(on.sendingProblem(question: "Why?", quote: quote("x"), stagedFileCount: 0, mode: .send))
    }

    func testFilesCommandsAndQueuesAreRefusedWithEverythingKept() {
        let q = quote("x")
        XCTAssertEqual(on.sendingProblem(question: "Why?", quote: q, stagedFileCount: 1, mode: .send), .withFiles)
        XCTAssertEqual(on.sendingProblem(question: " /compact", quote: q, stagedFileCount: 0, mode: .send), .withCommand)
        XCTAssertEqual(on.sendingProblem(question: "Why?", quote: q, stagedFileCount: 0, mode: .queueOnHost), .notNow)
        XCTAssertEqual(on.sendingProblem(question: "Why?", quote: q, stagedFileCount: 0, mode: .queueOnDevice), .notNow)
    }

    func testTheWholeBodyMayReachTheMessageLimitButNotPassIt() {
        let q = quote("ab\ncd")
        let question = "Why?"
        let exact = ChatQuoteFormat.body(question: question, quote: q).utf8.count
        let fits = ChatQuoting(control: .enabled, messageByteLimit: exact)
        XCTAssertNil(fits.sendingProblem(question: question, quote: q, stagedFileCount: 0, mode: .send))
        let over = ChatQuoting(control: .enabled, messageByteLimit: exact - 1)
        XCTAssertEqual(
            over.sendingProblem(question: question, quote: q, stagedFileCount: 0, mode: .send),
            .messageTooLong(bytes: exact, limit: exact - 1)
        )
    }

    func testLinePrefixesAndMultibyteQuestionsCountTowardTheLimit() {
        // Eleven lines: eleven prefixes and ten breaks around "a" and "b".
        let q = quote("a" + String(repeating: "\n", count: 10) + "b")
        let question = "Pourquoi ça ?"
        let body = ChatQuoteFormat.body(question: question, quote: q)
        XCTAssertEqual(body.utf8.count, "Quoted excerpt\n".utf8.count + 11 * 2 + 2 + 10 + 2 + question.utf8.count)
        let limit = ChatQuoting(control: .enabled, messageByteLimit: body.utf8.count - 1)
        XCTAssertNotNil(limit.sendingProblem(question: question, quote: q, stagedFileCount: 0, mode: .send))
    }

    // MARK: - The composer's rules with a quote

    private func layout(
        _ draft: String, quote: ChatQuote?, mode: ChatSubmitControl.Mode = .send,
        files: Int = 0, quoting: ChatQuoting? = nil, steer: Bool = false
    ) -> ChatComposerLayout {
        var composer = ChatComposerState(
            submit: ChatSubmitControl(mode: mode), useCommands: .enabled, quoting: quoting ?? on
        )
        composer.attachments.items = (0..<files).map { ChatAttachmentPreview(id: "f\($0)", name: "f", kind: .file) }
        let turn = steer ? ChatTurnControls(turnID: "t", cancel: .enabled, steer: .enabled) : ChatTurnControls()
        return ChatComposerLayout(draft: draft, composer: composer, turn: turn, quote: quote)
    }

    func testAQuotedQuestionSendsDirectly() {
        let ready = layout("Why?", quote: quote("x"))
        XCTAssertTrue(ready.canSubmit)
        XCTAssertFalse(ready.queues)
        XCTAssertNil(ready.quoteNotice)
    }

    func testAQuoteWithoutAQuestionWaitsQuietly() {
        let empty = layout("", quote: quote("x"))
        XCTAssertFalse(empty.canSubmit)
        XCTAssertNil(empty.quoteNotice, "the empty field already says what is missing")
    }

    func testABusyHostNeitherQueuesNorSteersAQuote() {
        let busy = layout("Why?", quote: quote("x"), mode: .queueOnHost, steer: true)
        XCTAssertFalse(busy.canSubmit)
        XCTAssertFalse(busy.queues, "the button keeps its send glyph")
        XCTAssertFalse(busy.canSteer)
        XCTAssertEqual(busy.quoteNotice, .notNow)
        let offline = layout("Why?", quote: quote("x"), mode: .queueOnDevice)
        XCTAssertFalse(offline.canSubmit)
        XCTAssertFalse(offline.queues)
    }

    func testFilesAndCommandsExplainTheConflictOnce() {
        XCTAssertEqual(layout("Why?", quote: quote("x"), files: 1).quoteNotice, .withFiles)
        let command = layout("/compact", quote: quote("x"))
        XCTAssertEqual(command.quoteNotice, .withCommand)
        XCTAssertFalse(command.blocksSlashCommand)
        XCTAssertFalse(command.canSubmit)
    }

    func testWithoutAQuoteNothingChanges() {
        let plain = layout("later", quote: nil, mode: .queueOnHost, steer: true)
        XCTAssertTrue(plain.queues)
        XCTAssertTrue(plain.canSubmit)
        XCTAssertTrue(plain.canSteer)
        XCTAssertFalse(plain.hasQuote)
        XCTAssertNil(plain.quoteNotice)
    }

    func testAQuoteStagedBeforeTheHostTurnedQuotingOffCannotBeSent() {
        let off = layout("Why?", quote: quote("x"), quoting: ChatQuoting())
        XCTAssertFalse(off.canSubmit)
        XCTAssertNotNil(off.quoteNotice)
    }
}
