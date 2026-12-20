import XCTest

final class SessionFactsUITests: XCTestCase {
    func testModelChipAndContextMeterKeepTheirWords() {
        let app = XCUIApplication()
        app.launchArguments = ["-scenario", "sessionFacts"]
        app.launch()
        let meter = app.descendants(matching: .any)["conversation.contextMeter"]
        XCTAssertTrue(meter.waitForExistence(timeout: 10))
        XCTAssertEqual(meter.label, "Context used")
        XCTAssertEqual(meter.value as? String, "62 percent")
        let model = app.descendants(matching: .any)["conversation.model"]
        XCTAssertEqual(model.value as? String, "Haiku 5.5")
        XCTAssertTrue(app.staticTexts["conversation.sessionFacts"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "session-facts"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
