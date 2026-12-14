import ChatCore
import ChatReplay
@_spi(ChatReplay) import ChatUI
import QuartzCore
import SwiftUI
import UIKit

/// Replays a `ChatReplayWorkload` through `ChatConversation` and measures
/// what the renderer does with it: each stage of the work, whole main-thread
/// turns, frames, how fresh the screen is, memory, where the opening
/// paragraph sits, whether a selection survives, and whether the settled text
/// matches one-shot `ChatMarkdown`.
///
/// Launch arguments:
///
///     -replay <workload>          one of ChatReplayFixtures.workloadNames
///     -replayMode following|selected|away
///                                 following: nothing selected, tail followed
///                                 selected: "original file" selected while following
///                                 away: pause, let a UI test scroll away and select, continue
///     -replayPauseAt <generation> pause after this snapshot until replay.continue
///     -replayPauseAtCheckpoints   pause at checkpoints (Copy) until replay.continue
///     -replayProbes off           time only turns and frames, without stage probes
///     -replayCycles <n>           open, replay and close n times, then wait 10 s
///     -replayRun <label>          names the report
///     -replayRevision <git sha>   recorded in the report
///     -replayExit                 quit once the report is written
@MainActor
struct ReplayOptions {
    var workload: String
    var mode = "following"
    var pauseAt: Int?
    var pausesAtCheckpoints = false
    var probes = true
    var cycles = 1
    var run = "run"
    var revision = "unknown"
    var exits = false

    init?(_ arguments: [String]) {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let workload = value("-replay") else { return nil }
        self.workload = workload
        mode = value("-replayMode") ?? mode
        pauseAt = value("-replayPauseAt").flatMap(Int.init)
        pausesAtCheckpoints = arguments.contains("-replayPauseAtCheckpoints")
        probes = value("-replayProbes") != "off"
        cycles = value("-replayCycles").flatMap(Int.init) ?? 1
        run = value("-replayRun") ?? run
        revision = value("-replayRevision") ?? revision
        exits = arguments.contains("-replayExit")
        if mode == "away", pauseAt == nil { pauseAt = 20 }
    }
}

// MARK: - Host

/// The host's side: one conversation whose rows are set from the workload's
/// snapshots, as a host maps its own events.
@MainActor
@Observable
final class ReplayHost {
    private(set) var snapshot: ChatSnapshot
    var draft = ""
    var quote: ChatQuote?

    @ObservationIgnored private(set) var rows: [(id: String, text: String)] = []
    @ObservationIgnored private(set) var conversationID = ChatReplayFixtures.conversationID
    @ObservationIgnored private(set) var accessLost = false

    static let prompt = "Walk me through the migration."

    init() {
        snapshot = Self.make(ChatReplayFixtures.conversationID, rows: [])
    }

    func apply(_ text: String, _ step: ChatReplayStep.Snapshot) {
        if step.conversationID != conversationID {
            conversationID = step.conversationID
            rows = []
        }
        if let index = rows.firstIndex(where: { $0.id == step.rowID }) {
            rows[index].text = text
        } else {
            rows.append((step.rowID, text))
        }
        snapshot = Self.make(conversationID, rows: rows)
    }

    func loseAccess() {
        accessLost = true
        rows = []
        snapshot = .accessLost(conversationID: conversationID, reason: ChatNotice(
            id: "lost", kind: .readOnly, title: "You no longer have access to this conversation."
        ))
    }

    private static func make(_ conversationID: String, rows: [(id: String, text: String)]) -> ChatSnapshot {
        ChatSnapshot(
            conversationID: conversationID,
            phase: .working,
            turns: [ChatTurn(
                id: "replay-prompt",
                prompt: ChatMessage(id: "replay-prompt", role: .user, text: prompt),
                entries: rows.map { .message(ChatMessage(id: $0.id, role: .assistant, text: $0.text)) },
                isNewest: true
            )],
            paging: ChatPaging(tailID: rows.last?.id ?? "replay-prompt"),
            input: .composer(ChatComposerState(placeholder: "Message the agent"))
        )
    }
}

// MARK: - Screen

struct ReplayScreen: View {
    @State private var model: ReplayModel

    init(options: ReplayOptions) {
        _model = State(initialValue: ReplayModel(options: options))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(model.status)
                    .accessibilityIdentifier("replay.status")
                Spacer()
                Button("Reveal code") { model.revealCode() }
                    .accessibilityIdentifier("replay.revealCode")
                Button("Continue") { model.resume() }
                    .accessibilityIdentifier("replay.continue")
            }
            .font(.system(size: 11))
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .padding(6)
            .background(.yellow.opacity(0.2))
            Text(model.result)
                .font(.system(size: 9))
                .lineLimit(2)
                .accessibilityIdentifier("replay.result")
            if model.isPresented {
                ChatConversation(
                    snapshot: model.host.snapshot,
                    draft: Binding(get: { model.host.draft }, set: { model.host.draft = $0 }),
                    quote: Binding(get: { model.host.quote }, set: { model.host.quote = $0 }),
                    onIntent: { _ in }
                )
            } else {
                Color.clear
            }
        }
        .task { await model.start() }
    }
}

// MARK: - Model

@MainActor
@Observable
final class ReplayModel {
    let options: ReplayOptions
    private(set) var host = ReplayHost()
    private(set) var status = "loading"
    private(set) var result = ""
    private(set) var isPresented = true

    @ObservationIgnored private var resumeContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var recorder: ReplayRecorder?

    init(options: ReplayOptions) {
        self.options = options
    }

    func resume() {
        resumeContinuation?.resume()
        resumeContinuation = nil
    }

    func revealCode() {
        recorder?.revealCode()
    }

    private func pause(_ label: String) async {
        status = "paused:" + label
        await withCheckedContinuation { resumeContinuation = $0 }
        status = "running"
    }

    func start() async {
        guard let workload = ChatReplayFixtures.workload(named: options.workload) else {
            status = "unknown workload"
            return
        }
        // Let launch settle before the clock starts.
        try? await Task.sleep(for: .seconds(1))
        let baseline = ReplayRecorder.footprint()
        var reports: [ReplayReport] = []
        var cycleFootprints: [UInt64] = []
        for cycle in 0..<options.cycles {
            if cycle > 0 {
                host = ReplayHost()
                isPresented = true
                try? await Task.sleep(for: .milliseconds(500))
            }
            status = "running"
            reports.append(await replay(workload, cycle: cycle))
            if options.cycles > 1 {
                isPresented = false
                host = ReplayHost()
                try? await Task.sleep(for: .seconds(2))
                cycleFootprints.append(ReplayRecorder.footprint())
            }
        }
        var report = reports[reports.count - 1]
        if options.cycles > 1 {
            // Retained growth is read after everything has gone and settled.
            try? await Task.sleep(for: .seconds(10))
            report.memory.cycles = ReplayReport.Cycles(
                count: options.cycles,
                baseline: baseline,
                afterEach: cycleFootprints,
                tenSecondsAfterLast: ReplayRecorder.footprint()
            )
        }
        let path = report.write()
        result = report.headline
        status = "done"
        print("REPLAY_REPORT \(path)")
        print("REPLAY_SUMMARY \(report.headline)")
        if options.exits {
            try? await Task.sleep(for: .milliseconds(300))
            exit(0)
        }
    }

    private func replay(_ workload: ChatReplayWorkload, cycle: Int) async -> ReplayReport {
        let recorder = ReplayRecorder(workload: workload, options: options, host: host)
        self.recorder = recorder
        recorder.begin()
        var cursor = ChatReplayCursor(workload)
        var origin = DispatchTime.now().uptimeNanoseconds
        let selects = options.mode == "selected"

        while !cursor.isFinished {
            let next = cursor.nextTime!
            let now = DispatchTime.now().uptimeNanoseconds
            let due = origin + UInt64(next) * 1000
            if due > now {
                // A strict main-queue timer: as a host's network callback would
                // arrive, late only when the main thread is busy.
                await Self.sleep(nanoseconds: due - now)
            }
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - origin) / 1000)
            let batch = cursor.due(at: elapsed)
            for step in batch {
                let scheduled = origin + UInt64(step.time) * 1000
                switch step.event {
                case .snapshot(let snapshot):
                    let started = DispatchTime.now().uptimeNanoseconds
                    let text = workload.text(of: snapshot)
                    host.apply(text, snapshot)
                    recorder.applied(snapshot, text: text, scheduled: scheduled, started: started)
                    if snapshot.generation == options.pauseAt {
                        let paused = DispatchTime.now().uptimeNanoseconds
                        recorder.pausing()
                        await pause("generation \(snapshot.generation)")
                        recorder.resumed(selectingIfNeeded: true)
                        origin += DispatchTime.now().uptimeNanoseconds - paused
                    }
                case .checkpoint(let name):
                    recorder.checkpoint(name)
                    if options.pausesAtCheckpoints {
                        let paused = DispatchTime.now().uptimeNanoseconds
                        recorder.pausing()
                        await pause(name)
                        recorder.checkedCopy(at: name)
                        recorder.resumed(selectingIfNeeded: false)
                        origin += DispatchTime.now().uptimeNanoseconds - paused
                    }
                case .loseAccess:
                    host.loseAccess()
                    recorder.lostAccess(scheduled: scheduled)
                case .staleResult(let generation):
                    // The renderer's own results cannot be reached from
                    // here: it drops stale ones itself, which
                    // ChatMarkdownFeedTests checks at these same moments.
                    // The harness only counts them.
                    recorder.staleResult(generation)
                }
            }
            if selects { recorder.selectWhenReady() }
        }
        // Settle: wait until the last snapshot has been drawn (a slow
        // renderer may still be catching up), then one quiet second, then
        // read the screen.
        let settling = DispatchTime.now().uptimeNanoseconds
        while !recorder.isCaughtUp, DispatchTime.now().uptimeNanoseconds - settling < 60_000_000_000 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        recorder.caughtUp(afterMs: Double(DispatchTime.now().uptimeNanoseconds - settling) / 1e6)
        try? await Task.sleep(for: .seconds(1))
        return recorder.finish(cycle: cycle)
    }

    private static func sleep(nanoseconds: UInt64) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.schedule(deadline: .now() + .nanoseconds(Int(nanoseconds)), leeway: .nanoseconds(0))
            timer.setEventHandler {
                timer.cancel()
                continuation.resume()
            }
            timer.resume()
        }
    }
}
