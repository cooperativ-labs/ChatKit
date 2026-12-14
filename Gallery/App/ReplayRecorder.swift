import ChatCore
import ChatReplay
@_spi(ChatReplay) import ChatUI
import QuartzCore
import UIKit

/// Measures one replay. Everything it records happens on the main thread,
/// where the renderer runs, and its own per-frame work is a few clock reads.
@MainActor
final class ReplayRecorder {
    private let workload: ChatReplayWorkload
    private let options: ReplayOptions
    private let host: ReplayHost

    // Turns of the main run loop, from waking to sleeping again.
    private struct Turn {
        var start: UInt64
        var end: UInt64 = 0
        var stages = [UInt64](repeating: 0, count: ChatRenderProbe.Stage.allCases.count)
        var applied = 0
        var committed = false
        var rendered = false
    }

    private var turns: [Turn] = []
    private var turn: Turn?
    private var stageDurations: [ChatRenderProbe.Stage: [Double]] = [:]
    private var parseBytes: [Int] = []

    private struct Generation {
        let generation: Int
        let utf8Count: Int
        let scheduled: UInt64
        let applied: UInt64
        var committed: UInt64?
    }

    private var generations: [Generation] = []
    private var uncommitted: [Int] = []
    /// UTF-8 sizes of the snapshots messages started showing this turn.
    private var committedThisTurn: [Int] = []
    private var currentText = ""
    private var lastApplyByRow: [String: String] = [:]
    private var appliedPerTurn: [Int] = []
    private var lateApplications: [Double] = []
    private var staleResults = 0
    private var accessLostAt: UInt64?

    private var ticks: [(timestamp: Double, target: Double)] = []
    private var footprintBaseline: UInt64 = 0
    private var footprintPeak: UInt64 = 0

    private var active = false
    private var began: UInt64 = 0
    private var observers: [CFRunLoopObserver] = []
    private var displayLink: CADisplayLink?
    private var thermalAtStart = ProcessInfo.processInfo.thermalState

    // The opening paragraph and the reader's selection in it.
    private weak var opening: UITextView?
    private var openingIdentity: ObjectIdentifier?
    private var openingIdentityChanges = 0
    private var viewportBaseline: CGFloat?
    private var viewportSamples = 0
    private var maxDrift: CGFloat = 0
    private var forcedJumps = 0
    private var lastViewportY: CGFloat?
    private var tracksViewport = false
    private var selection: (range: NSRange, text: String)?
    private var selectionMadeBy: String?
    private var selectionLosses: [ReplayReport.Loss] = []
    private var selectionChecks = 0
    private var lastSelectionIntact = true

    private var copies: [ReplayReport.Copy] = []
    private var lastCopied: String?
    private var checkpoints: [String] = []

    init(workload: ChatReplayWorkload, options: ReplayOptions, host: ReplayHost) {
        self.workload = workload
        self.options = options
        self.host = host
    }

    // MARK: Lifecycle

    func begin() {
        footprintBaseline = Self.footprint()
        footprintPeak = footprintBaseline
        began = Self.now
        thermalAtStart = ProcessInfo.processInfo.thermalState
        tracksViewport = options.mode != "following"

        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, Int.min) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.turnBegan() }
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.turnEnded() }
        }
        for observer in [wake, sleep].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.tick(_:)))
        let maximum = Float(UIScreen.main.maximumFramesPerSecond)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maximum, maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        displayLink = link

        if options.probes {
            ChatRenderProbe.sink = { [weak self] event in
                MainActor.assumeIsolated { self?.probe(event) }
            }
        }
        ChatRenderProbe.copied = { [weak self] text in
            MainActor.assumeIsolated { self?.lastCopied = text }
        }
        // The renderer says what it drew, with or without the stage probes:
        // a snapshot may be drawn turns after it was applied, or replaced
        // by a newer one before it is drawn at all.
        ChatRenderProbe.committed = { [weak self] size in
            MainActor.assumeIsolated { self?.committed(size) }
        }
        active = true
    }

    func pausing() {
        active = false
        turn = nil
    }

    func resumed(selectingIfNeeded: Bool) {
        if selectingIfNeeded, options.mode == "away" {
            // Whatever a UI test selected with a real gesture stands; with
            // nothing selected, the proposal's phrase is selected here.
            if let view = findOpening(), view.selectedRange.length > 0 {
                selection = (view.selectedRange, (view.text as NSString).substring(with: view.selectedRange))
                selectionMadeBy = "gesture"
            } else {
                select()
            }
            viewportBaseline = openingY()
            lastViewportY = viewportBaseline
        }
        active = true
    }

    func finish(cycle: Int) -> ReplayReport {
        active = false
        displayLink?.invalidate()
        displayLink = nil
        for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observers = []
        ChatRenderProbe.sink = nil
        ChatRenderProbe.copied = nil
        ChatRenderProbe.committed = nil
        return report(cycle: cycle)
    }

    // MARK: Events from the replay

    func applied(_ snapshot: ChatReplayStep.Snapshot, text: String, scheduled: UInt64, started: UInt64) {
        let now = Self.now
        var generation = Generation(
            generation: snapshot.generation, utf8Count: text.utf8.count, scheduled: scheduled, applied: started
        )
        // An identical snapshot changes nothing on screen, so it is current
        // as soon as it is applied.
        if lastApplyByRow[snapshot.conversationID + "/" + snapshot.rowID] == text {
            generation.committed = now
        } else {
            uncommitted.append(generations.count)
        }
        lastApplyByRow[snapshot.conversationID + "/" + snapshot.rowID] = text
        generations.append(generation)
        currentText = text
        lateApplications.append(Double(Int64(started) - Int64(scheduled)) / 1e6)
        if active {
            if turn == nil { turnBegan() }
            turn?.applied += 1
        }
    }

    private func committed(_ size: Int) {
        committedThisTurn.append(size)
        if active {
            if turn == nil { turnBegan() }
            turn?.committed = true
        }
    }

    /// Every applied snapshot has reached the screen.
    var isCaughtUp: Bool { uncommitted.isEmpty }

    private var catchUpMs: Double?
    private var lastParseSize = 0

    func caughtUp(afterMs: Double) {
        catchUpMs = afterMs
    }

    func checkpoint(_ name: String) {
        checkpoints.append(name)
    }

    func lostAccess(scheduled: UInt64) {
        accessLostAt = scheduled
        // Nothing is left to draw: the rows went away with access.
        for index in uncommitted { generations[index].committed = Self.now }
        uncommitted = []
    }

    func staleResult(_ generation: Int) {
        staleResults += 1
    }

    func selectWhenReady() {
        guard selection == nil, let view = findOpening(), view.text == ChatReplayFixtures.openingSentence else { return }
        select(view)
    }

    // MARK: Probes and the run loop

    private func probe(_ event: ChatRenderProbe.Event) {
        let index = ChatRenderProbe.Stage.allCases.firstIndex(of: event.stage)!
        stageDurations[event.stage, default: []].append(Double(event.duration) / 1e6)
        // A background parse took no main-thread time.
        if active, event.stage != .backgroundParse {
            if turn == nil { turnBegan() }
            turn?.stages[index] += event.duration
        }
        if event.stage == .parse || event.stage == .backgroundParse {
            parseBytes.append(event.size)
            lastParseSize = event.size
        }
    }

    private func turnBegan() {
        guard active else { return }
        turn = Turn(start: Self.now)
    }

    private func turnEnded() {
        let now = Self.now
        if !committedThisTurn.isEmpty {
            // The newest applied snapshot of each drawn size is on screen,
            // and every snapshot applied before it has been overtaken.
            var reached = -1
            for size in committedThisTurn {
                if let position = uncommitted.lastIndex(where: { generations[$0].utf8Count == size }) {
                    reached = max(reached, position)
                }
            }
            if reached >= 0 {
                for index in uncommitted[...reached] { generations[index].committed = now }
                uncommitted.removeFirst(reached + 1)
            }
            committedThisTurn = []
            afterCommit()
        }
        guard active, var finished = turn else { return }
        finished.end = now
        finished.rendered = finished.stages[0] > 0 || finished.applied > 0 || finished.committed
        turns.append(finished)
        turn = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard active else { return }
        ticks.append((link.timestamp, link.targetTimestamp))
        let footprint = Self.footprint()
        if footprint > footprintPeak { footprintPeak = footprint }
        recordTranscript(onlyChanges: true)
        if tracksViewport, viewportBaseline != nil, let y = openingY() {
            viewportSamples += 1
            if let baseline = viewportBaseline { maxDrift = max(maxDrift, abs(y - baseline)) }
            if let last = lastViewportY, abs(y - last) > 1 { forcedJumps += 1 }
            lastViewportY = y
        }
    }

    /// After a turn that drew a new snapshot: is the reader's selection
    /// still the same text in the same view?
    private func afterCommit() {
        recordTranscript()
        if tracksViewport, viewportBaseline == nil, options.mode == "selected", selection != nil {
            viewportBaseline = openingY()
            lastViewportY = viewportBaseline
        }
        guard let selection, active else { return }
        selectionChecks += 1
        let generation = generations.last?.generation ?? 0
        var reason: String?
        if let view = opening, view.window != nil {
            if ObjectIdentifier(view) != openingIdentity {
                reason = "the text view was replaced"
            } else if view.selectedRange != selection.range {
                reason = "range \(view.selectedRange) instead of \(selection.range)"
            } else if (view.text as NSString).substring(with: view.selectedRange) != selection.text {
                reason = "the selected text changed"
            } else if !view.isFirstResponder {
                reason = "the text view stopped being first responder"
            }
        } else {
            reason = "the text view left the window"
            if let replacement = findOpening(), ObjectIdentifier(replacement) != openingIdentity {
                openingIdentityChanges += 1
            }
        }
        if let reason {
            if lastSelectionIntact { selectionLosses.append(.init(generation: generation, reason: reason)) }
            lastSelectionIntact = false
        } else {
            lastSelectionIntact = true
        }
    }

    // MARK: The opening paragraph

    private func findOpening() -> UITextView? {
        if let opening, opening.window != nil { return opening }
        let found = textViews().first { $0.text.hasPrefix(ChatReplayFixtures.openingSentence) && !$0.isEditable }
        if let found {
            if let identity = openingIdentity, identity != ObjectIdentifier(found) { openingIdentityChanges += 1 }
            opening = found
            openingIdentity = ObjectIdentifier(found)
        }
        return found
    }

    private func openingY() -> CGFloat? {
        guard let view = findOpening() else { return nil }
        return view.convert(view.bounds, to: nil).minY
    }

    private func select(_ given: UITextView? = nil) {
        guard let view = given ?? findOpening() else { return }
        let range = (view.text as NSString).range(of: ChatReplayFixtures.selectedPhrase)
        guard range.location != NSNotFound else { return }
        _ = view.becomeFirstResponder()
        view.selectedRange = range
        selection = (range, ChatReplayFixtures.selectedPhrase)
        selectionMadeBy = "harness"
        openingIdentity = ObjectIdentifier(view)
    }

    // MARK: Copy

    func checkedCopy(at checkpoint: String) {
        let expected = Self.lastCode(in: currentText) ?? ""
        let pasteboard = UIPasteboard.general.string
        copies.append(.init(
            checkpoint: checkpoint,
            expectedUTF8: expected.utf8.count,
            pasteboardUTF8: pasteboard?.utf8.count,
            probeUTF8: lastCopied?.utf8.count,
            equal: pasteboard.map { Array($0.utf8) == Array(expected.utf8) } ?? false,
            probeEqual: lastCopied.map { Array($0.utf8) == Array(expected.utf8) } ?? false,
            firstDifference: pasteboard.flatMap { Self.firstDifference(Array($0.utf8), Array(expected.utf8)) }
        ))
    }

    /// Scrolls the transcript so the code block's Copy is on screen.
    func revealCode() {
        guard let code = textViews().filter({ !$0.isEditable }).max(by: { $0.text.utf16.count < $1.text.utf16.count }),
              let scroll = transcriptScrollView()
        else { return }
        let frame = code.convert(code.bounds, to: scroll)
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, frame.minY - 160)), animated: false)
    }

    private static func lastCode(in text: String) -> String? {
        ChatMarkdown.blocks(from: text).reversed().lazy.compactMap { block -> String? in
            if case .code(_, let code) = block { return code }
            return nil
        }.first
    }

    private static func firstDifference(_ a: [UInt8], _ b: [UInt8]) -> Int? {
        if a == b { return nil }
        return Array(zip(a, b)).firstIndex { $0 != $1 } ?? min(a.count, b.count)
    }

    // MARK: Views

    private func window() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    private func textViews() -> [UITextView] {
        guard let window = window() else { return [] }
        var found: [UITextView] = []
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if let text = view as? UITextView { found.append(text) }
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    private func transcriptScrollView() -> UIScrollView? {
        guard let window = window() else { return nil }
        var stack: [UIView] = [window]
        var best: UIScrollView?
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, !(scroll is UITextView),
               scroll.contentSize.width <= scroll.bounds.width + 1,
               scroll.contentSize.height > (best?.contentSize.height ?? 0) {
                best = scroll
            }
            stack.append(contentsOf: view.subviews)
        }
        return best
    }

    /// The transcript's geometry after commits: every tenth, and whenever
    /// its text views appear or disappear.
    private(set) var transcriptTimeline: [String] = []
    private var transcriptCommits = 0
    private var lastTextViewsInTranscript: Int?
    private var lastTranscriptHeight: CGFloat = 0

    private func recordTranscript(onlyChanges: Bool = false) {
        guard active, let scroll = transcriptScrollView() else { return }
        if !onlyChanges { transcriptCommits += 1 }
        var count = 0
        var stack: [UIView] = scroll.subviews
        while let view = stack.popLast() {
            if view is UITextView, !(view as! UITextView).isEditable { count += 1 }
            stack.append(contentsOf: view.subviews)
        }
        let changed = (lastTextViewsInTranscript == 0) != (count == 0)
            || abs(scroll.contentSize.height - lastTranscriptHeight) > 100
        lastTextViewsInTranscript = count
        lastTranscriptHeight = scroll.contentSize.height
        guard changed || (!onlyChanges && transcriptCommits % 10 == 0) else { return }
        let generation = generations.last.map { "g\($0.generation) \($0.utf8Count)B" } ?? "-"
        transcriptTimeline.append((onlyChanges ? "frame " : "commit ") + "\(generation) textViews \(count) " + (transcriptGeometry() ?? ""))
    }

    /// Where the transcript is scrolled and what it holds, so a settled
    /// screen with no text can be told from one scrolled past its rows.
    private func transcriptGeometry() -> String? {
        guard let scroll = transcriptScrollView() else { return nil }
        let inset = scroll.adjustedContentInset
        var hosted = 0
        var stack: [UIView] = scroll.subviews
        while let view = stack.popLast() {
            hosted += 1
            stack.append(contentsOf: view.subviews)
        }
        func f(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        return "offset \(f(scroll.contentOffset.y)) content \(f(scroll.contentSize.height)) bounds \(f(scroll.bounds.height)) "
            + "inset \(f(inset.top))/\(f(inset.bottom)) maxOffset \(f(scroll.contentSize.height + inset.bottom - scroll.bounds.height)) views \(hosted)"
    }

    // MARK: Fidelity

    /// The reply's text views against one-shot `ChatMarkdown`: plain text,
    /// link destinations and attachments.
    private func fidelity() -> ReplayReport.Fidelity {
        var expectedTexts: [String] = []
        var expectedLinks: [String] = []
        var tables = 0
        for row in host.rows {
            for block in ChatMarkdown.blocks(from: row.text) {
                guard let rendered = Self.textViewText(of: block) else {
                    if case .table = block { tables += 1 }
                    continue
                }
                expectedTexts.append(rendered.text)
                expectedLinks += rendered.links
            }
        }
        let views = textViews()
            .filter { !$0.isEditable && $0.text != ReplayHost.prompt }
            .map { ($0, $0.convert($0.bounds, to: nil)) }
            .sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }
            .map(\.0)
        let actualTexts = views.map { $0.text ?? "" }
        var actualLinks: [String] = []
        var attachments = 0
        for view in views {
            let text = view.attributedText ?? NSAttributedString()
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let url = value as? URL { actualLinks.append(url.absoluteString) }
                if let string = value as? String { actualLinks.append(string) }
            }
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if value != nil { attachments += 1 }
            }
        }
        let ordered = host.rows.count == 1
        let textsEqual = ordered ? actualTexts == expectedTexts : Self.multiset(actualTexts).isSubset(of: expectedTexts)
        let linksEqual = ordered ? actualLinks == expectedLinks : Self.multiset(actualLinks).isSubset(of: expectedLinks)
        var firstMismatch: String?
        if !textsEqual {
            let index = Array(zip(actualTexts, expectedTexts)).firstIndex { $0 != $1 } ?? min(actualTexts.count, expectedTexts.count)
            let actual = index < actualTexts.count ? String(actualTexts[index].prefix(80)) : "(none)"
            let expected = index < expectedTexts.count ? String(expectedTexts[index].prefix(80)) : "(none)"
            firstMismatch = "view \(index): \(actual.debugDescription) vs \(expected.debugDescription)"
        }
        return .init(
            rows: host.rows.count,
            ordered: ordered,
            textViewsExpected: expectedTexts.count,
            textViewsFound: actualTexts.count,
            textsEqual: textsEqual,
            firstMismatch: firstMismatch,
            linksExpected: expectedLinks.count,
            linksFound: actualLinks.count,
            linksEqual: linksEqual,
            disallowedLinks: actualLinks.filter { link in
                !ChatMarkdown.allowedLinkSchemes.contains(URL(string: link)?.scheme?.lowercased() ?? "")
            }.count,
            attachments: attachments,
            tablesNotInspected: tables,
            transcript: transcriptGeometry()
        )
    }

    /// What `ChatMarkdownView` puts in a `UITextView` for a block, or nil
    /// for the blocks it draws otherwise (tables and rules).
    private static func textViewText(of block: ChatMarkdown.Block) -> (text: String, links: [String])? {
        func inline(_ text: String) -> (String, [String]) {
            let attributed = ChatMarkdown.inline(text)
            return (String(attributed.characters), attributed.runs.compactMap { $0.link?.absoluteString })
        }
        switch block {
        case .paragraph(let text), .quote(let text), .heading(_, let text):
            let (plain, links) = inline(text)
            return (plain, links)
        case .list(let items):
            let rendered = items.map { item -> (String, [String]) in
                let (plain, links) = inline(item.text)
                return (item.marker + "\t" + plain, links)
            }
            return (rendered.map(\.0).joined(separator: "\n"), rendered.flatMap(\.1))
        case .code(_, let code):
            return (code, [])
        case .table, .rule:
            return nil
        }
    }

    private static func multiset(_ values: [String]) -> Multiset { Multiset(values) }

    private struct Multiset {
        var counts: [String: Int] = [:]
        init(_ values: [String]) { for value in values { counts[value, default: 0] += 1 } }
        func isSubset(of values: [String]) -> Bool {
            let other = Multiset(values).counts
            return counts.allSatisfy { other[$0.key, default: 0] >= $0.value }
        }
    }

    // MARK: Report

    private func report(cycle: Int) -> ReplayReport {
        let frameDurations = ticks.map { ($0.target - $0.timestamp) * 1000 }
        let expected = ChatReplayStats.percentile(frameDurations, 0.5)
        let intervals = zip(ticks, ticks.dropFirst()).map { ($1.timestamp - $0.timestamp) * 1000 }
        let missed = intervals.reduce(0) { $0 + max(0, Int(($1 / expected).rounded()) - 1) }
        let refreshes = intervals.reduce(0) { $0 + max(1, Int(($1 / expected).rounded())) }
        let hitches = intervals.filter { $0 > expected * 1.5 }.count

        // A commit reaches the screen with the first frame after it.
        let tickTimes = ticks.map { (UInt64($0.timestamp * 1e9), UInt64($0.target * 1e9)) }
        func displayed(_ commit: UInt64) -> UInt64 {
            if let tick = tickTimes.first(where: { $0.0 >= commit }) { return tick.1 }
            return commit + UInt64(expected * 1e6)
        }
        var fromScheduled: [Double] = []
        var fromApplied: [Double] = []
        for generation in generations {
            guard let committed = generation.committed else { continue }
            let shown = displayed(committed)
            fromScheduled.append(Double(Int64(shown) - Int64(generation.scheduled)) / 1e6)
            fromApplied.append(Double(Int64(shown) - Int64(generation.applied)) / 1e6)
        }
        let settled = generations.last.flatMap { last in
            last.committed.map { Double(Int64(displayed($0)) - Int64(last.scheduled)) / 1e6 }
        }

        let allTurns = turns.map { Double($0.end - $0.start) / 1e6 }
        let updateTurns = turns.filter(\.rendered).map { Double($0.end - $0.start) / 1e6 }
        var stages: [String: ChatReplayStats.Summary] = [:]
        for stage in ChatRenderProbe.Stage.allCases {
            stages[stage.rawValue] = ChatReplayStats.Summary(stageDurations[stage] ?? [])
        }
        var perTurnStages: [String: ChatReplayStats.Summary] = [:]
        for (index, stage) in ChatRenderProbe.Stage.allCases.enumerated() {
            perTurnStages[stage.rawValue] = ChatReplayStats.Summary(
                turns.filter(\.rendered).map { Double($0.stages[index]) / 1e6 }
            )
        }
        // What the probes do not cover: SwiftUI's own update and layout, the
        // text views drawing, and the Core Animation commit.
        perTurnStages["other"] = ChatReplayStats.Summary(turns.filter(\.rendered).map { turn in
            Double(turn.end - turn.start) / 1e6 - Double(turn.stages.reduce(0, +)) / 1e6
        })
        let footprintEnd = Self.footprint()
        let scroll = transcriptScrollView()
        // Measured as `ChatTranscript` does: within the follow threshold of
        // the bottom of the visible area.
        let distanceFromBottom = scroll.map { scroll in
            Double(scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.contentOffset.y - scroll.bounds.height)
        }

        let environment = ReplayReport.Environment.current(
            expectedFrameMs: expected, thermalAtStart: thermalAtStart, windowWidth: window()?.bounds.width ?? 0
        )
        var report = ReplayReport(
            workload: workload.name,
            workloadDigest: workload.digest,
            summary: workload.summary,
            mode: options.mode,
            probes: options.probes,
            run: options.run,
            revision: options.revision,
            cycle: cycle,
            environment: environment,
            schedule: .init(
                snapshots: workload.snapshotCount,
                applied: generations.count,
                lateBy: ChatReplayStats.Summary(lateApplications),
                staleResults: staleResults,
                checkpoints: checkpoints,
                accessLost: accessLostAt != nil,
                scheduledDurationMs: Double(workload.duration) / 1000,
                wallDurationMs: Double(Self.now - began) / 1e6
            ),
            stages: stages,
            stagesPerUpdateTurn: perTurnStages,
            parseBytesMax: parseBytes.max() ?? 0,
            turns: .init(all: ChatReplayStats.Summary(allTurns), update: ChatReplayStats.Summary(updateTurns)),
            frames: .init(
                ticks: ticks.count,
                expectedMs: expected,
                intervals: ChatReplayStats.Summary(intervals),
                refreshes: refreshes,
                missedRefreshes: missed,
                missedPercent: refreshes > 0 ? Double(missed) / Double(refreshes) * 100 : 0,
                hitches: hitches
            ),
            freshness: .init(
                estimated: false,
                fromScheduled: ChatReplayStats.Summary(fromScheduled),
                fromApplied: ChatReplayStats.Summary(fromApplied),
                settledMs: settled,
                neverDrawn: generations.filter { $0.committed == nil }.count,
                catchUpAfterLastStepMs: catchUpMs,
                lastParseBytes: lastParseSize,
                finalBytes: currentText.utf8.count
            ),
            memory: .init(
                baseline: footprintBaseline,
                peak: footprintPeak,
                peakIncrease: footprintPeak &- footprintBaseline,
                end: footprintEnd
            ),
            viewport: .init(
                tracked: tracksViewport,
                samples: viewportSamples,
                maxDriftPt: Double(maxDrift),
                forcedJumps: forcedJumps,
                openingIdentityChanges: openingIdentityChanges,
                distanceFromBottomAfterSettle: distanceFromBottom,
                atTailAfterSettle: distanceFromBottom.map { $0 <= ChatTailFollowState.defaultThreshold }
            ),
            selection: .init(
                made: selection != nil,
                madeBy: selectionMadeBy,
                text: selection?.text,
                checks: selectionChecks,
                losses: selectionLosses,
                intactAtEnd: selection != nil ? lastSelectionIntact : nil
            ),
            fidelity: fidelity(),
            copies: copies
        )
        report.transcriptTimeline = transcriptTimeline
        report.headline = report.makeHeadline()
        return report
    }

    // MARK: Clock and memory

    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Keeps the display link from retaining the recorder.
    private final class Tick: NSObject {
        weak var recorder: ReplayRecorder?
        init(_ recorder: ReplayRecorder) { self.recorder = recorder }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { recorder?.tick(link) }
        }
    }
}
