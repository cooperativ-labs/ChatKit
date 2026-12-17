import XCTest

/// The transcript moves itself to follow the tail and to hold a paused
/// position. Neither may take back a scroll of the reader's (coo:1554).
final class ReaderScrollUITests: XCTestCase {
    private var app: XCUIApplication!
    private var transcript: XCUIElement { app.scrollViews["conversation.transcript"].firstMatch }
    private var jump: XCUIElement { app.buttons["conversation.jumpToLatest"] }

    override func setUp() {
        continueAfterFailure = false
    }

    /// The finger leaves within the follow threshold and the flick goes on
    /// beyond it.
    func testAShortFlickFromAStreamingTailIsNotPulledBack() {
        launch()
        flick(from: 0.5, to: 0.57)
        XCTAssertTrue(jump.waitForExistence(timeout: 2), "The flick did not release the tail.")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(jump.exists, "The tail pulled the reader back.")
    }

    func testTheStatusBarReachesTheTopFromAPausedPosition() {
        launch()
        for _ in 0..<3 {
            flick(from: 0.3, to: 0.8)
            Thread.sleep(forTimeInterval: 1.2)
        }
        XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch.tap()
        // A pull back comes while the scroll runs or just after it.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(app.buttons["Load earlier messages"].isHittable, "The transcript is not at its top.")
    }

    func testAFlingBackToAStreamingTailFollowsItAgain() {
        launch()
        flick(from: 0.3, to: 0.8)
        XCTAssertTrue(jump.waitForExistence(timeout: 2))
        for _ in 0..<5 { flick(from: 0.6, to: 0.15) }
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(jump.exists, "The transcript does not follow the tail.")
    }

    /// A flick toward the tail that stops short of it, in history, while
    /// the reply streams below.
    func testAFlickDownInHistoryStaysWhereItStops() {
        launch()
        pauseInHistory()
        flick(from: 0.6, to: 0.4)
        assertStaysPut()
    }

    /// A slow drag toward the tail, with no coast after it.
    func testASlowDragDownInHistoryStaysWhereItStops() {
        launch()
        pauseInHistory()
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7)).press(
            forDuration: 0.3,
            thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.35)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        assertStaysPut()
    }

    /// A slow drag toward history, with no coast after it.
    func testASlowDragUpInHistoryStaysWhereItStops() {
        launch()
        pauseInHistory()
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.35)).press(
            forDuration: 0.3,
            thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        assertStaysPut()
    }

    private func pauseInHistory() {
        for _ in 0..<2 {
            flick(from: 0.3, to: 0.8)
            Thread.sleep(forTimeInterval: 1.2)
        }
        XCTAssertTrue(jump.waitForExistence(timeout: 2))
    }

    /// The text in the middle of the transcript once the scroll settles is
    /// still there seconds later.
    private func assertStaysPut(file: StaticString = #filePath, line: UInt = #line) {
        Thread.sleep(forTimeInterval: 1.5)
        guard let (label, settled) = middleText() else {
            return XCTFail("No text in view.", file: file, line: line)
        }
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(now.exists, "\"\(label.prefix(40))\" left the transcript.", file: file, line: line)
            XCTAssertEqual(now.frame.minY, settled, accuracy: 2, "The transcript moved by itself.", file: file, line: line)
        }
    }

    private func middleText() -> (String, CGFloat)? {
        let middle = transcript.frame.midY
        return app.staticTexts.allElementsBoundByIndex
            .filter { $0.frame.height > 0 && transcript.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .filter { !$0.label.isEmpty }
            .min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }
            .map { ($0.label, $0.frame.minY) }
    }

    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-readingDrift", "local", "-driftStream"]
        app.launch()
        XCTAssertTrue(transcript.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func flick(from start: CGFloat, to end: CGFloat) {
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: start)).press(
            forDuration: 0.01,
            thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: end)),
            withVelocity: .fast, thenHoldForDuration: 0
        )
    }
}
