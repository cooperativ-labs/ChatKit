import XCTest
@testable import ChatUI

/// Push-to-talk and tap-to-latch share one press, so the only thing separating
/// them is this state machine. These cases stand in for gestures that cannot be
/// exercised without a finger and a microphone.
final class MicPressInteractionTests: XCTestCase {
    func testTapStartsOnPressAndLatchesOnQuickRelease() {
        var interaction = MicPressInteraction()

        XCTAssertEqual(interaction.pressDown(), .start)
        XCTAssertEqual(interaction.pressUp(duration: 0.08), .none)
        XCTAssertEqual(interaction.state, .latched)
        XCTAssertFalse(interaction.isPushToTalk)
    }

    func testSecondTapStopsALatchedSession() {
        var interaction = MicPressInteraction()

        _ = interaction.pressDown()
        _ = interaction.pressUp(duration: 0.08)

        XCTAssertEqual(interaction.pressDown(), .none)
        XCTAssertEqual(interaction.pressUp(duration: 0.09), .stop)
        XCTAssertEqual(interaction.state, .idle)
    }

    func testHoldStopsOnRelease() {
        var interaction = MicPressInteraction()

        XCTAssertEqual(interaction.pressDown(), .start)
        XCTAssertTrue(interaction.isPushToTalk)
        XCTAssertEqual(interaction.pressUp(duration: 4.2), .stop)
        XCTAssertEqual(interaction.state, .idle)
    }

    /// A release exactly at the threshold counts as a hold; anything below it
    /// must latch, or a slightly slow tap would silently end the recording.
    func testThresholdBoundaryFavoursLatchingBelowAndHoldingAt() {
        var slowTap = MicPressInteraction()
        _ = slowTap.pressDown()
        XCTAssertEqual(slowTap.pressUp(duration: 0.349), .none)
        XCTAssertEqual(slowTap.state, .latched)

        var hold = MicPressInteraction()
        _ = hold.pressDown()
        XCTAssertEqual(hold.pressUp(duration: 0.35), .stop)
        XCTAssertEqual(hold.state, .idle)
    }

    func testRepeatedPressDownDoesNotStartASecondSession() {
        var interaction = MicPressInteraction()

        XCTAssertEqual(interaction.pressDown(), .start)
        XCTAssertEqual(interaction.pressDown(), .none)
        XCTAssertEqual(interaction.pressUp(duration: 1), .stop)
    }

    func testStrayReleaseWithoutAPressDoesNothing() {
        var interaction = MicPressInteraction()

        XCTAssertEqual(interaction.pressUp(duration: 2), .none)
        XCTAssertEqual(interaction.state, .idle)
    }

    /// A session that ends underneath a finger that is still down must not have
    /// the eventual release stop anything: by then there is nothing to stop.
    func testReleaseAfterAnExternallyEndedSessionIsInert() {
        var interaction = MicPressInteraction()

        _ = interaction.pressDown()
        interaction.sessionEnded()

        XCTAssertEqual(interaction.pressUp(duration: 3), .none)
        XCTAssertEqual(interaction.state, .idle)
    }

    func testExternallyEndedSessionResetsTheControl() {
        var interaction = MicPressInteraction()

        _ = interaction.pressDown()
        _ = interaction.pressUp(duration: 0.05)
        interaction.sessionEnded()

        XCTAssertEqual(interaction.state, .idle)
        XCTAssertEqual(interaction.pressDown(), .start)
    }

    func testAdoptingARunningSessionMakesTheNextTapStopIt() {
        var interaction = MicPressInteraction()
        interaction.adoptExistingSession()

        XCTAssertEqual(interaction.state, .latched)
        XCTAssertEqual(interaction.pressDown(), .none)
        XCTAssertEqual(interaction.pressUp(duration: 0.05), .stop)
    }

    func testAdoptingDoesNotDisturbAPressInFlight() {
        var interaction = MicPressInteraction()

        _ = interaction.pressDown()
        interaction.adoptExistingSession()

        XCTAssertEqual(interaction.state, .deciding)
        XCTAssertEqual(interaction.pressUp(duration: 1), .stop)
    }
}
