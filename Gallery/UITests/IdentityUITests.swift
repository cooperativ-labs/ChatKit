import XCTest

/// A reader's selection and a code block's Copy feedback while a reply is
/// replaced by newer snapshots, through `ChatConversation` and real text
/// views. The cases are `IdentityCases` in the gallery app.
final class IdentityUITests: XCTestCase, GalleryUITestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func open(_ arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments = arguments + ["-replayRevision", "uitest"]
        app.launch()
    }

    private func record(_ name: String) -> String {
        record(name, prefix: "IDENTITY_UITEST")
    }

    /// Insertions, removals, duplicates, table promotion, growing lists,
    /// fences and paragraphs, truncation and corrections around the
    /// selection keep it; edits to the selected words clear it; a larger
    /// text size restyles the text.
    func testSelectionsSurviveChangesAroundThemAndAreClearedWhenTheirWordsChange() {
        open(["-identityCheck"])
        waitForStatus("done", timeout: 180)
        let result = record("identity")
        XCTAssertTrue(result.hasPrefix("identity "), result)
        XCTAssertFalse(result.contains("failed"), result)
    }

    /// "Copied" describes the code that was copied: when the fence grows in
    /// the moment Copy is tapped, it reads "Copy code" at once rather than
    /// for the rest of the feedback's 1.5 s.
    func testCopyFeedbackEndsWhenTheCodeChanges() throws {
        open(["-identityCheck", "-identityCheckCopy"])
        waitForStatus("paused:copy", timeout: 60)
        let copy = element("conversation.code.copy")
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        XCTAssertEqual(copy.label, "Copied", "unchanged code says it was copied")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(copy.label, "Copy code")
        element("replay.continue").tap()
        waitForStatus("paused:armed", timeout: 10)
        copy.tap()
        let tapped = Date()
        let label = copy.label
        let elapsed = Date().timeIntervalSince(tapped)
        print("IDENTITY_UITEST copy-feedback \(label) read \(elapsed) s after the tap returned")
        XCTAssertEqual(label, "Copy code", "stale feedback once the code changed")
        element("replay.continue").tap()
        waitForStatus("paused:copied-then-grew", timeout: 10)
        element("replay.continue").tap()
        waitForStatus("done", timeout: 30)
        let result = record("copy-feedback")
        XCTAssertTrue(result.contains("copy exact"), result)
    }
}
