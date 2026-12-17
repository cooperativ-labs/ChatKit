import ChatCore
import XCTest
@testable import ChatUI

/// Telling the reader's own scrolling from everything else that changes the
/// offset. A mistake either way moves the transcript under the reader.
@MainActor
final class ChatReadingScrollTests: XCTestCase {
    func testScrollingUpHeadsToHistoryWhateverTheTailDoes() {
        XCTAssertTrue(metrics(900, of: 2_000).movedTowardHistory(since: metrics(1_000, of: 2_000)))
        XCTAssertTrue(metrics(900, of: 2_032).movedTowardHistory(since: metrics(1_000, of: 2_000)))
        XCTAssertFalse(metrics(1_100, of: 2_000).movedTowardHistory(since: metrics(1_000, of: 2_000)))
    }

    func testTheTailMovingUnderTheReaderIsNotScrollingUp() {
        // A long reply is corrected to a shorter one.
        XCTAssertFalse(metrics(1_648, of: 1_648).movedTowardHistory(since: metrics(2_000, of: 2_000)))
        // The scroll to the tail that follows rests above the padding.
        XCTAssertFalse(metrics(1_623, of: 1_648).movedTowardHistory(since: metrics(1_640, of: 1_648)))
        // The end of a bounce, while the reply grows.
        XCTAssertFalse(metrics(2_010, of: 2_100).movedTowardHistory(since: metrics(2_040, of: 2_000)))
        // Rows above were measured again.
        XCTAssertFalse(metrics(800, of: 1_800).movedTowardHistory(since: metrics(1_000, of: 2_000)))
    }

    func testOnlyAnOffsetTakenByTheEndOfTheContentIsClamped() {
        XCTAssertTrue(metrics(1_648, of: 1_648).wasClamped(since: metrics(1_900, of: 2_000)))
        XCTAssertFalse(metrics(900, of: 1_648).wasClamped(since: metrics(1_000, of: 2_000)))
        XCTAssertFalse(metrics(2_000, of: 2_000).wasClamped(since: metrics(1_000, of: 2_000)))
    }

    /// A tap on the status bar, at the tail of a streaming reply.
    func testAScrollNoGestureReportsIsTheReadersUntilItEnds() async {
        let scroll = ChatReadingScroll()
        var animating = true
        var moving: [Bool] = []
        scroll.scrollViewIsAnimating = { animating }
        scroll.metrics = metrics(2_000, of: 2_000)
        let ended = expectation(description: "ended")
        let observe = {
            scroll.observeReaderScroll(isFollowing: true) {
                moving.append(scroll.isUserMoving)
                if !scroll.isUserMoving { ended.fulfill() }
            }
        }
        // The transcript's own scroll to the tail.
        scroll.metrics = metrics(2_032, of: 2_032)
        observe()
        XCTAssertEqual(moving, [])

        scroll.metrics = metrics(1_700, of: 2_032)
        observe()
        observe()
        XCTAssertEqual(moving, [true])
        animating = false
        await fulfillment(of: [ended], timeout: 2)
        XCTAssertEqual(moving, [true, false])
    }

    /// After scrolling up, Jump to latest starts an animation of the
    /// transcript's own before the offset has changed.
    func testJumpingToTheTailForgetsWhereTheReaderWasHeading() {
        let scroll = ChatReadingScroll()
        scroll.scrollViewIsAnimating = { true }
        scroll.metrics = metrics(1_000, of: 2_000)
        scroll.metrics = metrics(900, of: 2_000)
        XCTAssertTrue(scroll.isHeadingToHistory)
        scroll.willScrollToTail()
        scroll.observeReaderScroll(isFollowing: true) { XCTFail("This is not the reader's scroll.") }
        XCTAssertFalse(scroll.isScrollingForReader)
    }

    /// Selecting past the edge, or VoiceOver, scrolls with no gesture. New
    /// rows are measured on the way, so the length of the content changes.
    func testAnOffsetChangeThatLeavesRowsInPlaceIsNeverUndone() async throws {
        let marker = ChatReadingMarker(rowID: "reply", location: .row)
        let (scroll, reading, moves) = paused(at: marker, rowTop: 10)

        scroll.metrics = metrics(900, of: 2_300)
        let scrolled = geometry([marker: 110])
        try await restore(scroll, reading, scrolled)
        XCTAssertEqual(moves(), [])
        XCTAssertEqual(reading.sample?.primary.relativeY, 110)
    }

    func testARowPushedDownIsStillBroughtBack() async throws {
        let marker = ChatReadingMarker(rowID: "reply", location: .row)
        let (scroll, reading, moves) = paused(at: marker, rowTop: 10)

        scroll.metrics = metrics(1_000, of: 2_300)
        try await restore(scroll, reading, geometry([marker: 110]))
        XCTAssertEqual(moves(), [1_100])
    }

    // MARK: -

    private func paused(
        at marker: ChatReadingMarker, rowTop: CGFloat
    ) -> (ChatReadingScroll, ChatReadingAnchorState, () -> [CGFloat]) {
        let scroll = ChatReadingScroll()
        let reading = ChatReadingAnchorState()
        var moves: [CGFloat] = []
        scroll.move = { moves.append($0) }
        scroll.metrics = metrics(1_000, of: 2_000)
        reading.followChanged(isFollowing: false)
        reading.record(geometry([marker: rowTop]))
        return (scroll, reading, { moves })
    }

    /// Settles at the paused position, then on `next`.
    private func restore(
        _ scroll: ChatReadingScroll, _ reading: ChatReadingAnchorState, _ next: ChatReadingGeometry
    ) async throws {
        let target = scroll.metrics
        scroll.metrics = metrics(1_000, of: 2_000)
        let sample = try XCTUnwrap(reading.sample)
        for (metrics, geometry) in [
            (scroll.metrics, geometry([sample.primary.marker: sample.primary.relativeY])), (target, next),
        ] {
            scroll.metrics = metrics
            scroll.record(geometry)
            reading.record(geometry)
            let evaluated = expectation(description: "evaluated")
            evaluated.assertForOverFulfill = false
            scroll.refreshMetrics = { evaluated.fulfill() }
            scroll.enqueue(reading: reading, snapshot: snapshot, realize: { _ in XCTFail("The row is laid out.") },
                           reportTail: { _ in })
            await fulfillment(of: [evaluated], timeout: 2)
        }
    }

    private var snapshot: ChatSnapshot {
        let reply = ChatEntry.message(.init(id: "reply", role: .assistant, text: ""))
        return ChatSnapshot(conversationID: "conversation", phase: .idle, turns: [.init(id: "turn", entries: [reply])],
                            paging: .init(tailID: "reply"), input: .composer(.init()))
    }

    private func geometry(_ rows: [ChatReadingMarker: CGFloat]) -> ChatReadingGeometry {
        .init(frames: rows.mapValues { CGRect(x: 0, y: $0, width: 100, height: 300) },
              viewport: CGRect(x: 0, y: 0, width: 100, height: 600))
    }

    private func metrics(_ offset: CGFloat, of maximum: CGFloat) -> ChatReadingScrollMetrics {
        .init(offset: CGPoint(x: 0, y: offset), maximumY: maximum,
              viewportSize: CGSize(width: 100, height: 600), topInset: 0)
    }
}
