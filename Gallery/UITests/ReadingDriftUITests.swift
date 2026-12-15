import XCTest

/// A measured baseline may drift. Only replay setup and evidence capture
/// are assertions here, so the same tests can compare a later candidate.
final class ReadingDriftUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testLocalPrepend() { measure("local") }
    func testDelayedFetch() { measure("fetched") }
    func testRepeatedHint() { measure("repeatedHint") }
    func testAnchoredActivityRegroups() { measure("regroup", extra: ["-driftActivity"]) }
    func testRegroupingAboveProse() { measure("regroup", extra: ["-driftProse"]) }
    func testDelayedAttachmentPreview() { measure("preview") }
    func testRequestFooter() { measure("footer") }
    func testProseReflow() { measure("reflow", extra: ["-driftProse"]) }
    func testTailStreaming() { measure("streaming") }
    func testConcurrentPrependAndStreaming() { measure("concurrent") }
    func testCustomCodeFont() { measure("local", extra: ["-driftCustomFont"]) }
    func testCustomProseFont() { measure("reflow", extra: ["-driftProse", "-driftCustomFont"]) }

    func testFixtureMatrix() {
        measureMatrix("-readingDriftMatrix", count: 12)
    }

    func testSourceMatrix() {
        measureMatrix("-readingSourceMatrix", count: 10)
    }

    func testRotation() { rotate(extra: ["-driftProse"]) }
    func testCustomFontRotation() { rotate(extra: ["-driftProse", "-driftCustomFont"]) }
    func testCodeRotation() { rotate() }
    func testCustomFontCodeRotation() { rotate(extra: ["-driftCustomFont"]) }
    func testCodeColumnRoundTrip() { measure("columnRoundTrip") }
    func testCustomFontCodeColumnRoundTrip() { measure("columnRoundTrip", extra: ["-driftCustomFont"]) }
    func testProseColumnRoundTrip() { measure("columnRoundTrip", extra: ["-driftProse"]) }
    func testCustomFontProseColumnRoundTrip() { measure("columnRoundTrip", extra: ["-driftProse", "-driftCustomFont"]) }
    func testCodeDynamicType() { measure("dynamicType") }
    func testCustomFontCodeDynamicType() { measure("dynamicType", extra: ["-driftCustomFont"]) }
    func testProseDynamicType() { measure("dynamicType", extra: ["-driftProse"]) }
    func testCustomFontProseDynamicType() { measure("dynamicType", extra: ["-driftProse", "-driftCustomFont"]) }

    func testHorizontalPanDuringRestore() {
        let app = XCUIApplication()
        app.launchArguments = ["-readingDrift", "horizontalPan"]
        app.launch()
        measure(in: app) { transcript in
            let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.25))
            let end = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    private func rotate(extra: [String] = []) {
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-readingDrift", "rotation"] + extra
        app.launch()
        measure(in: app) { _ in
            for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
                device.orientation = orientation
                RunLoop.current.run(until: Date().addingTimeInterval(0.65))
            }
        }
    }

    private func measureMatrix(_ argument: String, count: Int) {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = [argument]
        app.launch()
        for index in 0..<count {
            measure(in: app)
            if index + 1 < count {
                app.buttons["drift.next"].tap()
            }
        }
    }

    private func measure(_ scenario: String, extra: [String] = []) {
        let app = XCUIApplication()
        app.launchArguments = ["-readingDrift", scenario] + extra
        app.launch()
        measure(in: app)
    }

    private func measure(in app: XCUIApplication, interaction: ((XCUIElement) -> Void)? = nil) {
        let transcript = app.scrollViews["conversation.transcript"].firstMatch
        guard transcript.waitForExistence(timeout: 15) else {
            XCTFail("The transcript did not appear.")
            return
        }
        let jump = app.buttons["conversation.jumpToLatest"]
        let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.2))
        let end = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.8))
        for _ in 0..<4 {
            if jump.exists { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        guard jump.exists else {
            XCTFail("The transcript did not release tail follow.")
            return
        }
        app.buttons["drift.measure"].tap()
        let status = app.staticTexts["drift.status"]
        if let interaction {
            let measuring = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Measuring"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [measuring], timeout: 4), .completed, status.label)
            interaction(transcript)
        }
        let recorded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Recorded"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [recorded], timeout: 20), .completed, "\(status.value ?? "") \(status.label)")
    }
}
