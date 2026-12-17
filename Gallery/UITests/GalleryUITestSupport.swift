import XCTest

/// A UI test case that drives one gallery app through `app`.
protocol GalleryUITestCase: XCTestCase {
    var app: XCUIApplication! { get }
}

extension GalleryUITestCase {
    /// The first element with this accessibility identifier, of whatever kind.
    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Waits, without touching the app for `seconds` while it works, until
    /// `replay.status` says `label`.
    func waitForStatus(_ label: String, quietly seconds: TimeInterval = 0, timeout: TimeInterval) {
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
        let status = element("replay.status")
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label), object: status
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed,
                       "waiting for \(label), saw \(status.label)")
    }

    /// Attaches and prints `replay.result`, and returns it. `prefix` names
    /// the harness in the printed line.
    func record(_ name: String, prefix: String) -> String {
        let result = element("replay.result").label
        let attachment = XCTAttachment(string: result)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("\(prefix) \(name) \(result)")
        return result
    }
}
