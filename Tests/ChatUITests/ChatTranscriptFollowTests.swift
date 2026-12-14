import XCTest
@testable import ChatUI

/// What decides whether the transcript keeps a follower at the tail once a
/// reply is drawn, which can be several snapshots after it arrived.
@MainActor
final class ChatTranscriptFollowTests: XCTestCase {
    func testAResizeOfTheNewestRowCountsNotItsFirstMeasurement() {
        let tail = ChatTailRowSize()
        XCTAssertFalse(tail.resized(.init(id: "reply", height: 120)), "a new row's arrival is followed elsewhere")
        XCTAssertTrue(tail.resized(.init(id: "reply", height: 180)), "a later snapshot drawn taller")
        XCTAssertFalse(tail.resized(.init(id: "reply", height: 180)), "the same height again")
        XCTAssertFalse(tail.resized(.init(id: "reply", height: 180.3)), "rounding is not a resize")
        XCTAssertFalse(tail.resized(.init(id: "reply", height: 179.9)), "nor is rounding down")
        XCTAssertTrue(tail.resized(.init(id: "reply", height: 151)), "a correction that shortened it")
        XCTAssertFalse(tail.resized(.init(id: "next", height: 400)), "a new newest row is not a resize")
        XCTAssertTrue(tail.resized(.init(id: "next", height: 420)))
    }

    /// A correction, or Latch Hub's cap keeping a long reply's start and a
    /// sliding end, can make the newest row much shorter while a follower
    /// is at the bottom. Left alone, the lazy transcript drew nothing there
    /// until a touch (coo:1503.bfg7), so a shrink keeps the tail in view too.
    func testAShrinkOfTheNewestRowKeepsTheTailInView() {
        let tail = ChatTailRowSize()
        _ = tail.resized(.init(id: "reply", height: 2_400))
        XCTAssertTrue(tail.resized(.init(id: "reply", height: 1_300)), "capped: the long line slid into the kept end")
        XCTAssertTrue(tail.resized(.init(id: "reply", height: 150)), "shorter again")
        XCTAssertFalse(tail.resized(.init(id: "reply", height: 150.4)), "rounding")
    }
}
