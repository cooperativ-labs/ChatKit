import UIKit
import XCTest

final class MessageActionUITests: XCTestCase {
    private let app = XCUIApplication()
    private let prompt = "Copy the **original** prompt."
    private let confirmationTitle = "Add to the end of your draft?"
    private let reply = "Newest **reply**.\\n\\n```swift\\n    let answer = 42\\n```"

    override func setUp() {
        continueAfterFailure = false
    }

    private func open(_ scenario: String, extra: [String] = []) {
        app.launchArguments = ["-scenario", scenario, "-controls", "-checkPasteboard"] + extra
        app.launch()
        XCTAssertTrue(element("host.pasteboard").waitForExistence(timeout: 10))
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func text(_ prefix: String) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func menu(_ title: String) -> XCUIElement {
        app.menuItems[title].firstMatch
    }

    private func menuButtons(_ titles: [String]) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(
            format: "label IN %@ AND NOT (identifier BEGINSWITH 'conversation.')", titles
        ))
    }

    private func menuButton(_ title: String) -> XCUIElement {
        menuButtons([title]).firstMatch
    }

    private func copyWas(_ escaped: String, log: String = "no intents") {
        let board = element("host.pasteboard")
        let copied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "pasteboard: " + escaped), object: board
        )
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed, board.label)
        XCTAssertEqual(element("host.log").label, log)
    }

    private func selectWord(in line: XCUIElement, x: CGFloat = 12) {
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        line.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x, dy: line.frame.height / 2)).doubleTap()
        XCTAssertTrue(menu("Message").waitForExistence(timeout: 5))
    }

    func testReplyMenuCopiesOriginalMarkdownAndKeepsAskFirst() {
        open("messageActions")
        selectWord(in: text("Newest reply"))
        XCTAssertEqual(app.menuItems.allElementsBoundByIndex.first?.label, "Ask about this")
        XCTAssertTrue(menu("Copy").exists)
        menu("Message").tap()
        menuButton("Copy message").tap()
        copyWas(reply)
    }

    func testPromptMenuCopiesOriginalTextWithNoAskAction() {
        open("messageActions")
        selectWord(in: text(prompt))
        XCTAssertFalse(menu("Ask about this").exists)
        menu("Message").tap()
        XCTAssertFalse(menuButton("Use as draft").exists)
        menuButton("Copy message").tap()
        copyWas(prompt)
    }

    private func openDraftMenu() {
        selectWord(in: text(prompt))
        menu("Message").tap()
    }

    private func assertDraftReuseEmittedOnce(draft: String) {
        XCTAssertEqual(element("host.log").label, "useAsDraft(action-prompt;\(prompt))")
        XCTAssertEqual(element("host.draft").label, "draft: " + draft)
    }

    func testUseAsDraftFillsEmptyDraftWithoutSubmitting() {
        open("useAsDraft")
        openDraftMenu()
        menuButton("Use as draft").tap()
        XCTAssertFalse(app.alerts[confirmationTitle].exists)
        assertDraftReuseEmittedOnce(draft: prompt)
    }

    func testUseAsDraftWithWordsCanCancelOrAppendAfterABlankLine() {
        open("useAsDraft", extra: ["-draft", "My draft"])
        openDraftMenu()
        menuButton("Use as draft").tap()
        let alert = app.alerts[confirmationTitle]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["The prompt will be added after a blank line."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(element("host.log").label, "no intents")
        XCTAssertEqual(element("host.draft").label, "draft: My draft")

        openDraftMenu()
        menuButton("Use as draft").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Add to draft"].tap()
        assertDraftReuseEmittedOnce(draft: "My draft\n\n" + prompt)
    }

    func testUseAsDraftShowsTheCurrentDraftConflict() {
        for (conflict, reason) in [
            ("files", "Send or remove the staged files before editing."),
            ("quote", "Send or remove the quote before editing."),
            ("dictating", "Finish dictation before editing."),
            ("request", "Answer the request first."),
        ] {
            open("useAsDraft", extra: ["-draftConflict", conflict])
            openDraftMenu()
            let useAsDraft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Use as draft")).firstMatch
            XCTAssertTrue(useAsDraft.exists, conflict)
            XCTAssertFalse(useAsDraft.isEnabled, conflict)
            XCTAssertTrue(useAsDraft.label.contains(reason) || app.staticTexts[reason].exists, useAsDraft.debugDescription)
            XCTAssertEqual(element("host.log").label, "no intents")
            app.terminate()
        }
    }

    func testUseAsDraftIsAbsentOnReadOnlyPromptsRepliesAndCommandCards() {
        open("messageActionsReadOnly")
        openDraftMenu()
        XCTAssertFalse(menuButton("Use as draft").exists)
        XCTAssertEqual(element("host.log").label, "no intents")
        app.terminate()

        open("useAsDraft")
        selectWord(in: text("Newest reply"))
        menu("Message").tap()
        XCTAssertFalse(menuButton("Use as draft").exists)
        menuButton("Copy message").tap()

        let command = text("/work")
        if !command.isHittable { app.swipeDown() }
        XCTAssertTrue(command.isHittable)
        command.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 20, dy: command.frame.height / 2)).doubleTap()
        XCTAssertTrue(menu("Copy").waitForExistence(timeout: 5))
        XCTAssertFalse(menu("Message").exists)
        XCTAssertFalse(menuButton("Use as draft").exists)
        XCTAssertEqual(element("host.log").label, "no intents")
    }

    private func waitForDraftReuseToBeDisabled() {
        let policy = element("host.draftReusePolicy")
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Reuse off"), object: policy)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 24), .completed)
    }

    func testUseAsDraftFromAnOpenMenuDoesNothingAfterPolicyIsTurnedOff() {
        open("useAsDraft", extra: ["-checkDraftActions", "-draft", "My draft"])
        element("host.scheduleDisableDraftReuse").tap()
        openDraftMenu()
        let action = menuButton("Use as draft")
        XCTAssertTrue(action.exists)
        waitForDraftReuseToBeDisabled()
        XCTAssertTrue(action.exists)
        action.tap()
        XCTAssertFalse(app.alerts[confirmationTitle].exists)
        XCTAssertEqual(element("host.log").label, "no intents")
        XCTAssertEqual(element("host.draft").label, "draft: My draft")
    }

    func testPromptAccessibilityActionUsesTheSameConfirmationAndWithdrawsItWhenDisabled() {
        open("useAsDraft", extra: ["-checkDraftActions", "-draft", "My draft"])
        element("host.invokePromptAction").tap()
        let alert = app.alerts[confirmationTitle]
        let actions = element("host.promptActions")
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        XCTAssertEqual(actions.label, "Copy message, Use as draft (handled)")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["The prompt will be added after a blank line."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(element("host.log").label, "no intents")

        element("host.scheduleDisableDraftReuse").tap()
        element("host.invokePromptAction").tap()
        XCTAssertTrue(alert.exists)
        waitForDraftReuseToBeDisabled()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(element("host.log").label, "no intents")
        XCTAssertEqual(element("host.draft").label, "draft: My draft")
    }

    func testCodeMenuCopiesIndentationWithoutFencesAndKeepsActionOrder() {
        open("messageActions")
        selectWord(in: text("    let answer = 42"), x: 43)
        menu("Message").tap()
        XCTAssertEqual(menuButtons(["Copy code", "Copy message"]).allElementsBoundByIndex.map(\.label), ["Copy code", "Copy message"])
        menuButton("Copy code").tap()
        copyWas("    let answer = 42")
    }

    func testNewestReplyCopyBarAtDefaultAndLargestSizeIn320Points() {
        for extra in [[], ["-width", "320", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]] {
            open("messageActions", extra: extra)
            let bars = app.buttons.matching(identifier: "conversation.reply.copy")
            let copy = bars.firstMatch
            XCTAssertTrue(copy.waitForExistence(timeout: 5))
            XCTAssertEqual(bars.count, 1)
            XCTAssertGreaterThanOrEqual(copy.frame.width + 0.001, 44)
            XCTAssertGreaterThanOrEqual(copy.frame.height + 0.001, 44)
            XCTAssertTrue(copy.isHittable)
            XCTAssertGreaterThan(copy.frame.minY, text("Newest reply").frame.minY)
            copy.tap()
            copyWas(reply)

            let code = text("    let answer = 42")
            let before = code.frame.minY
            element("host.togglePhase").tap()
            XCTAssertFalse(copy.exists)
            XCTAssertEqual(code.frame.minY, before, accuracy: 1)
            element("host.togglePhase").tap()
            XCTAssertTrue(copy.isHittable)
            XCTAssertEqual(code.frame.minY, before, accuracy: 1)
            app.terminate()
        }
        open("working")
        XCTAssertFalse(element("conversation.reply.copy").exists)
        copyWas("uncopied")
    }

    func testQueuedMenuCopiesAndRoutesEachExistingControlOnce() {
        open("queueMany")
        let copied = "Run the tests next"
        let steered = "steerWaiting(messageID: \"first\", turnID: \"turn-1\")"
        let edited = "editWaiting(messageID: \"second\")"
        let removed = "removeWaiting(messageID: \"third\")"
        let allActions = ["Copy text", "Steer", "Edit", "Delete"]

        func tap(_ action: String, offered: [String] = ["Copy text", "Steer", "Edit", "Delete"]) {
            let first = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Queued message 1")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            first.press(forDuration: 0.8)
            XCTAssertEqual(menuButtons(allActions).allElementsBoundByIndex.map(\.label), offered)
            menuButton(action).tap()
        }

        tap("Copy text")
        copyWas(copied)
        tap("Steer")
        copyWas(copied, log: steered)
        tap("Edit", offered: ["Copy text", "Edit", "Delete"])
        copyWas(copied, log: [steered, edited].joined(separator: " | "))
        tap("Delete")
        copyWas(copied, log: [steered, edited, removed].joined(separator: " | "))
    }

    func testReadOnlyToolMenuStillShowsDetailsAndCopiesSummary() {
        open("messageActionsReadOnly")
        let tool = element("conversation.activity.disclosure")
        XCTAssertTrue(tool.waitForExistence(timeout: 5))
        tool.press(forDuration: 0.8)
        XCTAssertEqual(menuButtons(["Show details", "Copy text"]).allElementsBoundByIndex.map(\.label), ["Show details", "Copy text"])
        menuButton("Show details").tap()
        XCTAssertTrue(app.staticTexts["swift test --filter Copy"].waitForExistence(timeout: 5))
        copyWas("uncopied")
        tool.press(forDuration: 0.8)
        XCTAssertTrue(menuButton("Hide details").exists)
        menuButton("Copy text").tap()
        copyWas("swift test --filter Copy")
        let queueText = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Queued message 1")).firstMatch
        XCTAssertTrue(queueText.exists)
        queueText.press(forDuration: 0.8)
        XCTAssertEqual(
            menuButtons(["Copy text", "Steer", "Edit", "Delete"]).allElementsBoundByIndex.map(\.label),
            ["Copy text"]
        )
        menuButton("Copy text").tap()
        copyWas("Run the tests next")
    }

    func testOldMenuCannotCopyAfterLossOfAccessOrConversationSwitch() {
        for (event, after) in [
            ("host.scheduleLoseAccess", "conversation.readOnly"),
            ("host.scheduleSwitchChat", "conversation.composer.field"),
        ] {
            open("messageActions")
            element(event).tap()
            selectWord(in: text("Newest reply"))
            menu("Message").tap()
            XCTAssertTrue(menuButton("Copy message").exists)

            let oldReply = text("Newest reply")
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: oldReply)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 27), .completed)
            XCTAssertTrue(element(after).exists)
            let oldCopy = menuButton("Copy message")
            if oldCopy.exists { oldCopy.tap() }
            copyWas("uncopied")
            app.terminate()
        }
    }

    func testFailedSendCopiesAndEmitsExistingIntent() {
        open("messageActionsFailedSend")
        element("conversation.operation.copyText").tap()
        copyWas("Failed send: exact **text**.", log: "resolveOperation(failed-copy;copyText)")
    }
}
