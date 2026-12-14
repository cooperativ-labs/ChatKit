import ChatCore
import ChatReplay
import XCTest
@_spi(ChatReplay) @testable import ChatUI

/// The feed parses off the main actor and commits on it. Here its work is
/// run by hand, on a simulated clock and in chosen orders, so every race is
/// deterministic: late results, results for rows or conversations that went
/// away, and corrections that overtake a parse.
@MainActor
final class ChatMarkdownFeedTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    /// Runs a feed's parses and wakes when the test says.
    @MainActor
    final class Manual {
        struct Parse {
            let text: String
            let started: UInt64
            let done: @MainActor ([ChatMarkdown.SourcedBlock], UInt64) -> Void
        }

        var now: UInt64 = 0
        var parses: [Parse] = []
        var wakes: [(at: UInt64, done: @MainActor () -> Void)] = []
        var maxParsesAtOnce = 0
        /// Every parse delivered so far, to deliver again as a stale result.
        var delivered: [Parse] = []
        /// Called after each parse or wake `run` delivers.
        var afterEvent: (() -> Void)?

        var scheduler: ChatMarkdownFeed.Scheduler {
            ChatMarkdownFeed.Scheduler(
                now: { [unowned self] in MainActor.assumeIsolated { now } },
                parse: { [unowned self] text, done in
                    MainActor.assumeIsolated {
                        parses.append(Parse(text: text, started: now, done: done))
                        maxParsesAtOnce = max(maxParsesAtOnce, parses.count)
                    }
                },
                wake: { [unowned self] delay, done in
                    MainActor.assumeIsolated { wakes.append((now + delay, done)) }
                }
            )
        }

        func completeParse(_ index: Int = 0) {
            let parse = parses.remove(at: index)
            delivered.append(parse)
            parse.done(ChatMarkdown.sourcedBlocks(from: parse.text), 1)
        }

        /// Moves the clock to `time`, finishing each parse `parseTime` after
        /// it started and firing each wake when due, in time order.
        func run(until time: UInt64, parseTime: UInt64) {
            while true {
                let parseDue = parses.first.map { $0.started + parseTime }
                let wakeDue = wakes.map(\.at).min()
                guard let next = [parseDue, wakeDue].compactMap({ $0 }).min(), next <= time else { break }
                now = next
                if let parseDue, parseDue == next {
                    completeParse()
                } else if let index = wakes.firstIndex(where: { $0.at == next }) {
                    wakes.remove(at: index).done()
                }
                afterEvent?()
            }
            now = max(now, time)
        }
    }

    private func texts(_ entries: [ChatMarkdownIdentity.Entry]) -> [ChatMarkdown.Block] { entries.map(\.block) }

    func testTheFirstContentIsDrawnInTheUpdateThatBroughtIt() {
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        let entries = feed.entries(for: "Keep the original file.\n\n1. first")
        XCTAssertEqual(texts(entries), ChatMarkdown.blocks(from: "Keep the original file.\n\n1. first"))
        XCTAssertTrue(manual.parses.isEmpty, "nothing waits for a parse")
        XCTAssertEqual(feed.version, 0, "nothing to redraw: the body already has it")
    }

    func testALaterSnapshotIsShownWhenItsParseLands() {
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        _ = feed.entries(for: "Keep")
        manual.now = 100 * ms
        XCTAssertEqual(texts(feed.entries(for: "Keep the original")), ChatMarkdown.blocks(from: "Keep"),
                       "the last snapshot shown is drawn until the parse lands")
        XCTAssertTrue(feed.isCatchingUp)
        manual.completeParse()
        XCTAssertEqual(feed.version, 1)
        XCTAssertEqual(texts(feed.identity.entries), ChatMarkdown.blocks(from: "Keep the original"))
        XCTAssertFalse(feed.isCatchingUp)
        XCTAssertEqual(manual.wakes.count, 1, "asks once the commit has been drawn")
    }

    func testADelayedOldParseNeverShowsTheSuffixACorrectionRemoved() {
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        _ = feed.entries(for: "A | B\n--- | ---\n1 | value")
        manual.now = 100 * ms
        _ = feed.entries(for: "A | B\n--- | ---\n1 | value\n2 | value")
        // The correction arrives while the old parse runs.
        _ = feed.entries(for: "A | B\n--- | ---\n1 | VALUE")
        manual.completeParse()
        XCTAssertEqual(feed.version, 0, "the old result was dropped")
        XCTAssertEqual(manual.parses.map(\.text), ["A | B\n--- | ---\n1 | VALUE"], "the correction is parsed next")
        manual.completeParse()
        XCTAssertEqual(texts(feed.identity.entries), ChatMarkdown.blocks(from: "A | B\n--- | ---\n1 | VALUE"))
    }

    func testAResultDeliveredTwiceOrLateChangesNothing() {
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        _ = feed.entries(for: "one")
        manual.now = 100 * ms
        _ = feed.entries(for: "one two")
        manual.completeParse()
        let shown = feed.identity.entries.map(\.id)
        manual.now = 101 * ms
        manual.wakes.removeFirst().done()            // drawn
        manual.now = 200 * ms
        _ = feed.entries(for: "three")
        // The earlier parse's result arrives again, after a replacement.
        manual.delivered[0].done(ChatMarkdown.sourcedBlocks(from: "one two"), 1)
        XCTAssertEqual(feed.identity.entries.map(\.id), shown)
        XCTAssertEqual(feed.version, 1)
        manual.completeParse()
        XCTAssertEqual(texts(feed.identity.entries), ChatMarkdown.blocks(from: "three"))
    }

    func testWorkForARowThatWentAwayLandsNowhere() {
        let manual = Manual()
        var commits = 0
        ChatRenderProbe.committed = { _ in commits += 1 }
        defer { ChatRenderProbe.committed = nil }
        weak var gone: ChatMarkdownFeed?
        do {
            let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
            gone = feed
            _ = feed.entries(for: "Keep")
            manual.now = 10 * ms
            _ = feed.entries(for: "Keep the")        // waits for a wake
            manual.now = 40 * ms
            manual.wakes.removeFirst().done()        // starts a parse
            _ = feed.entries(for: "Keep the original")
        }
        XCTAssertNil(gone, "nothing in flight keeps the feed, or its text, alive")
        XCTAssertEqual(commits, 1, "the first content")
        manual.completeParse()
        manual.run(until: 1_000 * ms, parseTime: 1 * ms)
        XCTAssertEqual(commits, 1, "the parse and any wake found nothing to update")
    }

    func testCancelDropsWhatIsInFlight() {
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        _ = feed.entries(for: "a")
        manual.now = 100 * ms
        _ = feed.entries(for: "ab")
        feed.cancel()
        manual.completeParse()
        XCTAssertEqual(texts(feed.identity.entries), ChatMarkdown.blocks(from: "a"))
        // The next snapshot it is given starts over from what it shows.
        manual.now = 200 * ms
        _ = feed.entries(for: "abc")
        manual.completeParse()
        XCTAssertEqual(texts(feed.identity.entries), ChatMarkdown.blocks(from: "abc"))
    }

    /// Every workload, replayed on its own schedule with parses of 4 ms
    /// and with parses slower than the interval. Rows and conversations
    /// that go away take their feeds with them. Throughout:
    ///
    /// * one parse at a time per row;
    /// * commits at least the interval apart;
    /// * whatever is shown is the newest snapshot or an earlier state of it,
    ///   so a corrected suffix never reappears;
    /// * stale results redelivered at the workload's moments change nothing;
    /// * each row ends on its last snapshot, exactly as one-shot
    ///   `ChatMarkdown` reads it, with the opening keeping its identifier.
    func testEveryWorkloadEndsOnItsLastSnapshotWithBoundedWork() throws {
        // Parses slower than the interval matter where snapshots overtake
        // them; the every-boundary corpora only repeat the short case.
        let slow = Set(ChatReplayFixtures.workloadNames).subtracting(["corpus-characters", "corpus-scalars"])
        for parseTime: UInt64 in [4 * ms, 50 * ms] {
            for name in ChatReplayFixtures.workloadNames where parseTime < 33 * ms || slow.contains(name) {
                let workload = try XCTUnwrap(ChatReplayFixtures.workload(named: name))
                try replay(workload, parseTime: parseTime)
            }
        }
    }

    /// One rendered row: its feed, the work it asked for, the newest
    /// snapshot it was given and when it committed.
    @MainActor
    private final class Row {
        let feed: ChatMarkdownFeed
        let manual: Manual
        var latest = ""
        var commits: [UInt64] = []
        var openingID: Int?
        var violations: [String] = []

        init(now: UInt64) {
            manual = Manual()
            manual.now = now
            feed = ChatMarkdownFeed(scheduler: manual.scheduler)
            var version = 0
            manual.afterEvent = { [unowned self] in
                guard feed.version != version else { return }
                version = feed.version
                commits.append(manual.now)
                let shown = feed.identity.current ?? ""
                if !latest.utf8.starts(with: shown.utf8) {
                    violations.append("showed \(shown.utf8.count) bytes that do not lead to the newest \(latest.utf8.count)")
                }
            }
        }
    }

    private func replay(_ workload: ChatReplayWorkload, parseTime: UInt64) throws {
        let label = "\(workload.name) at \(parseTime / ms) ms per parse"
        var rows: [String: Row] = [:]
        var conversation: String?
        // Rows that went away: their work still runs, and must find nothing.
        var departed: [(feed: () -> ChatMarkdownFeed?, manual: Manual)] = []

        func depart() {
            for row in rows.values {
                departed.append(({ [weak feed = row.feed] in feed }, row.manual))
                row.manual.afterEvent = nil
            }
            rows = [:]
        }

        func settle(until time: UInt64) {
            for row in rows.values {
                row.manual.run(until: time, parseTime: parseTime)
            }
            for (_, manual) in departed { manual.run(until: time, parseTime: parseTime) }
        }

        for step in workload.steps {
            let time = UInt64(step.time) * 1000
            settle(until: time)
            switch step.event {
            case .snapshot(let snapshot):
                if snapshot.conversationID != conversation {
                    depart()
                    conversation = snapshot.conversationID
                }
                let text = workload.text(of: snapshot)
                let row = rows[snapshot.rowID] ?? Row(now: time)
                rows[snapshot.rowID] = row
                row.manual.now = time
                row.latest = text
                _ = row.feed.entries(for: text)
                if row.openingID == nil { row.openingID = row.feed.identity.entries.first?.id }
            case .loseAccess:
                depart()
            case .staleResult:
                for row in rows.values {
                    let before = row.feed.identity.entries.map(\.id)
                    let version = row.feed.version
                    if let old = row.manual.delivered.first {
                        old.done(ChatMarkdown.sourcedBlocks(from: old.text), 1)
                    }
                    XCTAssertEqual(row.feed.version, version, "\(label): a stale result is dropped")
                    XCTAssertEqual(row.feed.identity.entries.map(\.id), before, label)
                }
            case .checkpoint:
                break
            }
        }
        settle(until: UInt64(workload.duration) * 1000 + 10_000 * ms)
        for (feed, manual) in departed {
            XCTAssertNil(feed(), "\(label): a departed row's feed is gone")
            XCTAssertTrue(manual.parses.isEmpty && manual.wakes.isEmpty, label)
        }

        for (id, row) in rows {
            XCTAssertLessThanOrEqual(row.manual.maxParsesAtOnce, 1, "\(label) \(id): one parse at a time")
            XCTAssertEqual(row.violations, [], "\(label) \(id)")
            XCTAssertFalse(row.feed.isCatchingUp, "\(label) \(id): caught up")
            XCTAssertTrue(ChatMarkdownIdentity.bytesEqual(row.feed.identity.current, row.latest), "\(label) \(id): ends on the last snapshot")
            let expected = ChatMarkdown.blocks(from: row.latest)
            let shown = row.feed.identity.entries.map(\.block)
            XCTAssertEqual(shown.count, expected.count, "\(label) \(id)")
            XCTAssertTrue(zip(shown, expected).allSatisfy { ChatMarkdownIdentity.identical($0, $1) }, "\(label) \(id): equals one-shot ChatMarkdown")
            for (a, b) in zip(row.commits, row.commits.dropFirst()) {
                XCTAssertGreaterThanOrEqual(b - a, ChatMarkdownPacing.defaultInterval, "\(label) \(id): commits an interval apart")
            }
            if workload.name.hasPrefix("mixed") || workload.name.hasPrefix("fence") {
                XCTAssertEqual(row.feed.identity.entries.first?.id, row.openingID, "\(label): the opening kept its identifier")
            }
        }
    }

    func testABurstIsDrawnAFewTimesInsteadOfOnceASnapshot() throws {
        let workload = try XCTUnwrap(ChatReplayFixtures.workload(named: "mixed-burst"))
        let manual = Manual()
        let feed = ChatMarkdownFeed(scheduler: manual.scheduler)
        var submitted: [(time: UInt64, text: String)] = []
        var waited = 0
        var lags: [UInt64] = []
        var version = 0
        manual.afterEvent = {
            guard feed.version != version else { return }
            version = feed.version
            guard let shown = feed.identity.current,
                  let index = submitted.lastIndex(where: { ChatMarkdownIdentity.bytesEqual($0.text, shown) })
            else { return }
            // Every snapshot up to the one shown has been overtaken or shown.
            while waited <= index {
                lags.append(manual.now - submitted[waited].time)
                waited += 1
            }
        }
        for step in workload.steps {
            guard case .snapshot(let snapshot) = step.event else { continue }
            let time = UInt64(step.time) * 1000
            manual.run(until: time, parseTime: 3 * ms)
            manual.now = time
            let text = workload.text(of: snapshot)
            if submitted.isEmpty { waited = 1 }
            submitted.append((time, text))
            _ = feed.entries(for: text)
        }
        manual.run(until: UInt64(workload.duration) * 1000 + 1_000 * ms, parseTime: 3 * ms)
        XCTAssertEqual(feed.identity.current, workload.finalText)
        XCTAssertEqual(waited, submitted.count, "every snapshot was shown or overtaken")
        XCTAssertLessThan(feed.version, submitted.count / 3, "\(feed.version) commits for \(submitted.count) snapshots")
        // A snapshot that just missed a parse waits for that parse, its
        // drawing (taken as the 1 ms the feed waits to ask), the interval
        // and its own parse.
        XCTAssertLessThanOrEqual(lags.max() ?? 0, 3 * ms + 1 * ms + 33 * ms + 3 * ms + 2 * ms, "no snapshot waits much longer than an interval")
    }
}
