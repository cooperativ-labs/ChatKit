import XCTest

/// Streaming replays that need a person's hands: scrolling away from the tail
/// and selecting with a real gesture, and tapping Copy on a fence while it
/// grows. Each writes the same JSON report as a scripted replay, under a run
/// label starting with "uitest", for `Scripts/replay-report.swift`.
///
/// Only correctness is asserted here: settled text and copied code equal to
/// one-shot ChatMarkdown. Whether a selection survives or the viewport holds
/// still is measured and reported, because the targets for those belong to
/// later changes.
final class ReplayUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func open(_ arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments = arguments + ["-replayRevision", "uitest"]
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var status: String { element("replay.status").label }

    /// Waits without touching the app while it replays, then polls.
    private func wait(for label: String, quietly seconds: TimeInterval = 0, timeout: TimeInterval) {
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label), object: element("replay.status")
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, "waiting for \(label), saw \(status)")
    }

    private func record(_ name: String) -> String {
        let result = element("replay.result").label
        let attachment = XCTAttachment(string: result)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("REPLAY_UITEST \(name) \(result)")
        return result
    }

    /// The reader scrolls back up with a real drag, double-taps a word of the
    /// opening paragraph, and the reply keeps growing below.
    private func readAway(_ workload: String, pauseAt: Int, quietly seconds: TimeInterval) {
        open(["-replay", workload, "-replayMode", "away", "-replayPauseAt", String(pauseAt), "-replayRun", "uitest.away"])
        wait(for: "paused:generation \(pauseAt)", timeout: 120)
        let opening = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Keep the original file")).firstMatch
        let transcript = element("conversation.transcript")
        for _ in 0..<8 where !(opening.exists && opening.isHittable && opening.frame.minY > transcript.frame.minY + 20) {
            transcript.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(opening.isHittable, "the opening paragraph is on screen")
        // "original" sits about a quarter of the way along the first line.
        opening.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.2)).doubleTap()
        element("replay.continue").tap()
        wait(for: "done", quietly: seconds, timeout: 600)
        let result = record("away-\(workload)")
        XCTAssertTrue(result.contains("fidelity ok"), result)
    }

    func testReadingAwayWhileMixedMarkdownStreams() {
        readAway("mixed-paced", pauseAt: 20, quietly: 45)
    }

    func testReadingAwayWhileALongFenceStreams() {
        readAway("fence-closed", pauseAt: 60, quietly: 20)
    }

    /// Copy on the fence while it is open, and again once it closes, puts
    /// exactly the parser's code for the snapshot on screen on the pasteboard.
    func testCopyTakesTheVisibleCodeBeforeAndAfterTheFenceCloses() {
        open(["-replay", "fence-closed", "-replayMode", "following", "-replayPauseAtCheckpoints", "-replayRun", "uitest.copy"])
        for checkpoint in ["copy-open", "copy-closed"] {
            wait(for: "paused:" + checkpoint, quietly: checkpoint == "copy-open" ? 15 : 0, timeout: 600)
            element("replay.revealCode").tap()
            let copy = element("conversation.code.copy")
            XCTAssertTrue(copy.waitForExistence(timeout: 30))
            copy.tap()
            element("replay.continue").tap()
        }
        wait(for: "done", timeout: 600)
        let result = record("copy-fence")
        XCTAssertTrue(result.contains("copy copy-open ok"), result)
        XCTAssertTrue(result.contains("copy copy-closed ok"), result)
        XCTAssertTrue(result.contains("fidelity ok"), result)
    }

    /// A long fence as Latch Hub delivers it: once over 16 KiB every
    /// snapshot keeps the start and a sliding end, so the reply's row
    /// shrinks and grows while it streams. With the keyboard up on a phone,
    /// the transcript once went blank after the reply settled (coo:1503,
    /// both hosts) until the reader swiped. The settled screen must show the
    /// reply without a touch.
    func testACappedFenceStaysOnScreenWithTheKeyboardUp() {
        cappedFenceWithTheKeyboardUp([])
    }

    /// The same at the largest accessibility text size, where Latch saw it.
    func testACappedFenceStaysOnScreenWithTheKeyboardUpAtTheLargestTextSize() {
        cappedFenceWithTheKeyboardUp(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    }

    private func cappedFenceWithTheKeyboardUp(_ extra: [String]) {
        open(["-replay", "fence-closed-capped", "-replayMode", "following", "-replayPauseAt", "1", "-replayRun", "uitest.capped"] + extra)
        wait(for: "paused:generation 1", timeout: 60)
        let field = element("conversation.composer.field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "the keyboard is up")
        element("replay.continue").tap()
        wait(for: "done", quietly: 20, timeout: 600)
        let result = record("capped-fence-keyboard")
        XCTAssertTrue(result.contains("fidelity ok"), result)
        // Nothing touched the transcript since: the reply is drawn.
        let code = app.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", "\t")).firstMatch
        XCTAssertTrue(code.exists, "the capped fence's code is on screen")
    }
}
