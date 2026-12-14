import ChatCore
import XCTest
@testable import ChatUI

/// When a streamed message's snapshots are parsed and shown: one parse at a
/// time, one snapshot waiting, commits at least an interval apart, always
/// forwards while appends continue, the newest snapshot last, and nothing
/// stale after a correction.
final class ChatMarkdownPacingTests: XCTestCase {
    private typealias Pacing = ChatMarkdownPacing
    private let ms: UInt64 = 1_000_000

    private func ticket(_ actions: [Pacing.Action], file: StaticString = #filePath, line: UInt = #line) -> Pacing.Ticket? {
        for action in actions { if case .parse(let ticket) = action { return ticket } }
        XCTFail("expected a parse in \(actions)", file: file, line: line)
        return nil
    }

    func testTheFirstContentIsShownAtOnce() {
        var pacing = Pacing()
        XCTAssertEqual(pacing.submit("Keep", now: 5 * ms), [.showNow])
        XCTAssertEqual(pacing.shown, "Keep")
        XCTAssertFalse(pacing.isPending)
    }

    func testARowOpenedEmptyShowsItsFirstWordsAtOnce() {
        var pacing = Pacing()
        XCTAssertEqual(pacing.submit("", now: 0), [.showNow])
        XCTAssertEqual(pacing.submit("\n ", now: 1 * ms), [.showNow])
        XCTAssertEqual(pacing.submit("\n Keep", now: 2 * ms), [.showNow], "not held for the interval")
        XCTAssertEqual(pacing.submit("\n Keep the", now: 3 * ms), [.wake(at: 35 * ms)])
    }

    func testARepeatedSnapshotDoesNothing() {
        var pacing = Pacing()
        _ = pacing.submit("Keep", now: 0)
        XCTAssertEqual(pacing.submit("Keep", now: 100 * ms), [])
        XCTAssertNil(pacing.active)
    }

    func testALaterSnapshotWaitsForTheIntervalThenParsesOffTheMainActor() {
        var pacing = Pacing()
        _ = pacing.submit("Keep", now: 0)
        XCTAssertEqual(pacing.submit("Keep the", now: 10 * ms), [.wake(at: 33 * ms)])
        // A burst asks for one wake, not one each.
        XCTAssertEqual(pacing.submit("Keep the orig", now: 12 * ms), [])
        XCTAssertEqual(pacing.woke(now: 20 * ms), [], "too early: a wake from before")
        guard let parse = ticket(pacing.woke(now: 33 * ms)) else { return }
        XCTAssertEqual(parse.text, "Keep the orig", "the newest snapshot replaced the one waiting")
        XCTAssertEqual(pacing.finished(parse, now: 36 * ms).0, .commit)
        XCTAssertEqual(pacing.shown, "Keep the orig")
        XCTAssertFalse(pacing.isPending)
        XCTAssertEqual(pacing.drawn(now: 40 * ms), [])
    }

    func testTheIntervalRunsFromWhenACommitWasDrawn() {
        var pacing = Pacing()
        _ = pacing.submit("a", now: 0)
        guard let parse = ticket(pacing.submit("ab", now: 100 * ms)) else { return }
        XCTAssertEqual(pacing.finished(parse, now: 103 * ms).1, [.awaitDrawn])
        // Drawing it is slow; snapshots arriving meanwhile wait for it.
        XCTAssertEqual(pacing.submit("abc", now: 110 * ms), [])
        XCTAssertEqual(pacing.woke(now: 140 * ms), [], "nothing starts while a commit is drawn")
        XCTAssertEqual(pacing.drawn(now: 300 * ms), [.wake(at: 333 * ms)],
                       "the main thread gets the interval to itself before the next parse")
        XCTAssertEqual(ticket(pacing.woke(now: 333 * ms))?.text, "abc")
    }

    func testAfterAQuietIntervalASnapshotIsParsedAtOnce() {
        var pacing = Pacing()
        _ = pacing.submit("a", now: 0)
        XCTAssertNotNil(ticket(pacing.submit("ab", now: 200 * ms)))
    }

    func testOnlyOneParseRunsAndOnlyTheNewestSnapshotWaits() {
        var pacing = Pacing()
        _ = pacing.submit("a", now: 0)
        guard let first = ticket(pacing.submit("ab", now: 50 * ms)) else { return }
        for (index, text) in ["abc", "abcd", "abcde"].enumerated() {
            XCTAssertEqual(pacing.submit(text, now: (51 + UInt64(index)) * ms), [], "no second parse while one runs")
        }
        XCTAssertEqual(pacing.active, first)
        XCTAssertEqual(pacing.wanted, "abcde")
        // The older result is still an earlier state of the newest: shown,
        // and the newest is parsed an interval later.
        let (outcome, next) = pacing.finished(first, now: 60 * ms)
        XCTAssertEqual(outcome, .commit)
        XCTAssertEqual(pacing.shown, "ab")
        XCTAssertEqual(next, [.awaitDrawn])
        XCTAssertEqual(pacing.drawn(now: 62 * ms), [.wake(at: 95 * ms)])
        guard let second = ticket(pacing.woke(now: 95 * ms)) else { return }
        XCTAssertEqual(second.text, "abcde")
        XCTAssertEqual(pacing.finished(second, now: 95 * ms).0, .commit)
        XCTAssertEqual(pacing.shown, "abcde", "the trailing flush ends on the newest")
    }

    func testACorrectionTakesPrecedenceOverTheParseItOvertook() {
        var pacing = Pacing()
        _ = pacing.submit("Row | 1", now: 0)
        guard let stale = ticket(pacing.submit("Row | 1\nRow | 2", now: 40 * ms)) else { return }
        _ = pacing.submit("Row | VALUE", now: 41 * ms)
        let (outcome, next) = pacing.finished(stale, now: 50 * ms)
        XCTAssertEqual(outcome, .discard, "the suffix the correction removed is never shown")
        XCTAssertEqual(pacing.shown, "Row | 1")
        guard let correction = ticket(next) else { return }
        XCTAssertEqual(correction.text, "Row | VALUE", "an interval has passed since the last commit")
        XCTAssertEqual(pacing.finished(correction, now: 52 * ms).0, .commit)
        XCTAssertEqual(pacing.shown, "Row | VALUE")
        XCTAssertEqual(pacing.drawn(now: 53 * ms), [])
    }

    func testAShrinkDiscardsTheLongerParse() {
        var pacing = Pacing()
        _ = pacing.submit("0123456789", now: 0)
        guard let long = ticket(pacing.submit("0123456789abcdef", now: 40 * ms)) else { return }
        _ = pacing.submit("012345", now: 41 * ms)
        let (outcome, next) = pacing.finished(long, now: 45 * ms)
        XCTAssertEqual(outcome, .discard)
        XCTAssertEqual(pacing.shown, "0123456789")
        XCTAssertEqual(ticket(next)?.text, "012345")
    }

    func testAnEqualLengthRewriteIsAChange() {
        var pacing = Pacing()
        _ = pacing.submit("N | value", now: 0)
        guard let old = ticket(pacing.submit("N | value\n", now: 40 * ms)) else { return }
        _ = pacing.submit("N | VALUE\n", now: 41 * ms)
        XCTAssertEqual(pacing.finished(old, now: 45 * ms).0, .discard)
    }

    func testComposedAndDecomposedFormsAreDifferentBytes() {
        var pacing = Pacing()
        _ = pacing.submit("caf\u{E9}", now: 0)
        // Equal as Swift strings, different bytes: a new snapshot.
        XCTAssertEqual("caf\u{E9}", "cafe\u{301}")
        XCTAssertNotNil(ticket(pacing.submit("cafe\u{301}", now: 50 * ms)))
        // And a parse of one is not an earlier state of the other.
        var other = Pacing()
        _ = other.submit("x", now: 0)
        guard let composed = ticket(other.submit("caf\u{E9}", now: 50 * ms)) else { return }
        _ = other.submit("cafe\u{301}!", now: 51 * ms)
        XCTAssertEqual(other.finished(composed, now: 52 * ms).0, .discard)
    }

    func testReuseForOtherTextDiscardsTheOldParse() {
        var pacing = Pacing()
        _ = pacing.submit("first reply", now: 0)
        guard let old = ticket(pacing.submit("first reply grows", now: 40 * ms)) else { return }
        _ = pacing.submit("another reply", now: 41 * ms)
        XCTAssertEqual(pacing.finished(old, now: 42 * ms).0, .discard)
    }

    func testARegrowthThatExtendsTheParseAgainMayShowIt() {
        var pacing = Pacing()
        _ = pacing.submit("abc", now: 0)
        guard let parse = ticket(pacing.submit("abcX", now: 40 * ms)) else { return }
        _ = pacing.submit("abc", now: 41 * ms)
        _ = pacing.submit("abcXY", now: 42 * ms)
        // "abcX" is an earlier state of what is wanted now, whatever came
        // between: showing it shows nothing the newest snapshot lacks.
        XCTAssertEqual(pacing.finished(parse, now: 43 * ms).0, .commit)
    }

    func testAResultFromBeforeCancelOrAnOlderTicketIsDiscarded() {
        var pacing = Pacing()
        _ = pacing.submit("a", now: 0)
        guard let first = ticket(pacing.submit("ab", now: 40 * ms)) else { return }
        pacing.cancel()
        XCTAssertEqual(pacing.finished(first, now: 45 * ms).0, .discard)
        XCTAssertEqual(pacing.shown, "a")
        XCTAssertFalse(pacing.isPending)
        XCTAssertEqual(pacing.woke(now: 80 * ms), [], "a wake from before cancel does nothing")

        guard let second = ticket(pacing.submit("abc", now: 100 * ms)) else { return }
        XCTAssertEqual(pacing.finished(first, now: 101 * ms).0, .discard, "an older ticket, delivered late")
        XCTAssertEqual(pacing.active, second)
        XCTAssertEqual(pacing.finished(second, now: 102 * ms).0, .commit)
        XCTAssertEqual(pacing.finished(second, now: 103 * ms).0, .discard, "delivered twice")
        XCTAssertEqual(pacing.drawn(now: 104 * ms), [])
        XCTAssertEqual(pacing.drawn(now: 105 * ms), [], "drawn twice")
    }

    /// Appends every 2 ms for two seconds, parses taking 12 ms and drawing
    /// 20 ms: commits stay an interval apart from when the last was drawn,
    /// only move forwards, never stall, and end on the last snapshot.
    func testAnEndlessBurstStillShowsProgressAtABoundedRate() {
        var pacing = Pacing()
        let text = String(repeating: "word ", count: 2000)
        var now: UInt64 = 0
        var running: (ticket: Pacing.Ticket, done: UInt64)?
        var wake: UInt64?
        var drawing: UInt64?
        let drawTime = 20 * ms
        var commits: [(time: UInt64, size: Int)] = []
        var parses = 0

        func handle(_ actions: [Pacing.Action]) {
            for action in actions {
                switch action {
                case .showNow: commits.append((now, pacing.shown!.utf8.count))
                case .parse(let ticket):
                    XCTAssertNil(running, "one parse at a time")
                    running = (ticket, now + 12 * ms)
                    parses += 1
                case .wake(let time): wake = time
                case .awaitDrawn: drawing = now + drawTime
                }
            }
        }
        func runUntil(_ time: UInt64) {
            while true {
                let next = [running?.done, wake, drawing].compactMap { $0 }.filter { $0 <= time }.min()
                guard let next else { break }
                now = next
                if drawing == next {
                    drawing = nil
                    handle(pacing.drawn(now: now))
                } else if let current = running, current.done == next {
                    running = nil
                    let (outcome, actions) = pacing.finished(current.ticket, now: now)
                    if outcome == .commit { commits.append((now, current.ticket.text.utf8.count)) }
                    handle(actions)
                } else {
                    wake = nil
                    handle(pacing.woke(now: now))
                }
            }
            now = time
        }

        var size = 0
        for step in 0..<1000 {
            runUntil(UInt64(step) * 2 * ms)
            size += 5
            handle(pacing.submit(String(decoding: text.utf8.prefix(size), as: UTF8.self), now: now))
        }
        runUntil(10_000 * ms)

        XCTAssertEqual(commits.last?.size, size, "ends on the last snapshot")
        for (index, (a, b)) in zip(commits, commits.dropFirst()).enumerated() {
            // The first content is drawn in the update that brought it.
            let drawing = index == 0 ? 0 : drawTime
            XCTAssertGreaterThanOrEqual(b.time - a.time, drawing + pacing.interval, "an interval after the last was drawn")
            XCTAssertGreaterThan(b.size, a.size, "always forwards")
            XCTAssertLessThanOrEqual(b.time - a.time, drawTime + pacing.interval + 12 * ms, "never stalls")
        }
        XCTAssertLessThan(parses, 1000 / 10, "a fraction of the 1,000 snapshots is parsed")
    }
}
