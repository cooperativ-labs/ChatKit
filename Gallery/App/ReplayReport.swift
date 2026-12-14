import ChatReplay
import UIKit

/// One replay's measurements, written as JSON for `Scripts/replay-report.swift`.
/// Times are milliseconds, memory is bytes.
struct ReplayReport: Codable {
    var schema = 1
    var workload: String
    var workloadDigest: String
    var summary: String
    var mode: String
    var probes: Bool
    var run: String
    var revision: String
    var cycle: Int
    var environment: Environment
    var schedule: Schedule
    /// Every timed call of each stage.
    var stages: [String: ChatReplayStats.Summary]
    /// Each stage's total within each turn that drew a new snapshot.
    var stagesPerUpdateTurn: [String: ChatReplayStats.Summary]
    var parseBytesMax: Int
    var turns: Turns
    var frames: Frames
    var freshness: Freshness
    var memory: Memory
    var viewport: Viewport
    var selection: Selection
    var fidelity: Fidelity
    var copies: [Copy]
    var headline = ""
    /// The transcript's scroll geometry after commits (see ReplayRecorder).
    var transcriptTimeline: [String] = []

    struct Environment: Codable {
        var model: String
        var system: String
        var simulator: Bool
        var configuration: String
        var maximumFramesPerSecond: Int
        var observedFrameMs: Double
        var screenScale: Double
        var windowWidth: Double
        var contentSize: String
        var reduceMotion: Bool
        var lowPowerMode: Bool
        var thermalAtStart: String
        var thermalAtEnd: String
        var date: String

        @MainActor
        static func current(expectedFrameMs: Double, thermalAtStart: ProcessInfo.ThermalState, windowWidth: CGFloat) -> Self {
            #if DEBUG
            let configuration = "Debug"
            #else
            let configuration = "Release"
            #endif
            #if targetEnvironment(simulator)
            let simulator = true
            let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "simulator"
            #else
            let simulator = false
            var system = utsname()
            uname(&system)
            let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            #endif
            return Environment(
                model: model,
                system: UIDevice.current.systemName + " " + UIDevice.current.systemVersion,
                simulator: simulator,
                configuration: configuration,
                maximumFramesPerSecond: UIScreen.main.maximumFramesPerSecond,
                observedFrameMs: expectedFrameMs,
                screenScale: UIScreen.main.scale,
                windowWidth: windowWidth,
                contentSize: UIApplication.shared.preferredContentSizeCategory.rawValue,
                reduceMotion: UIAccessibility.isReduceMotionEnabled,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                thermalAtStart: thermalAtStart.name,
                thermalAtEnd: ProcessInfo.processInfo.thermalState.name,
                date: ISO8601DateFormatter().string(from: Date())
            )
        }
    }

    struct Schedule: Codable {
        var snapshots: Int
        var applied: Int
        /// How late each snapshot was applied after it was due.
        var lateBy: ChatReplayStats.Summary
        var staleResults: Int
        var checkpoints: [String]
        var accessLost: Bool
        var scheduledDurationMs: Double
        var wallDurationMs: Double
    }

    struct Turns: Codable {
        /// Every main run loop turn while replaying.
        var all: ChatReplayStats.Summary
        /// Turns that applied or drew a snapshot.
        var update: ChatReplayStats.Summary
    }

    struct Frames: Codable {
        var ticks: Int
        var expectedMs: Double
        var intervals: ChatReplayStats.Summary
        var refreshes: Int
        var missedRefreshes: Int
        var missedPercent: Double
        /// Frames more than 1.5 refreshes apart.
        var hitches: Int
    }

    struct Freshness: Codable {
        /// True when probes were off and each snapshot is taken to be drawn
        /// in the turn that applied it.
        var estimated: Bool
        /// From when each snapshot was due to the first frame that showed it
        /// or a newer one.
        var fromScheduled: ChatReplayStats.Summary
        /// From when each snapshot was applied.
        var fromApplied: ChatReplayStats.Summary
        /// The last snapshot, from when it was due.
        var settledMs: Double?
        var neverDrawn: Int
        /// How long after the last step until every snapshot was drawn; the
        /// screen is read one quiet second after that.
        var catchUpAfterLastStepMs: Double?
        var lastParseBytes: Int
        var finalBytes: Int
    }

    struct Memory: Codable {
        var baseline: UInt64
        var peak: UInt64
        var peakIncrease: UInt64
        var end: UInt64
        var cycles: Cycles?
    }

    struct Cycles: Codable {
        var count: Int
        var baseline: UInt64
        var afterEach: [UInt64]
        var tenSecondsAfterLast: UInt64
    }

    struct Viewport: Codable {
        var tracked: Bool
        var samples: Int
        var maxDriftPt: Double
        /// Frames where the opening paragraph moved more than 1 pt.
        var forcedJumps: Int
        var openingIdentityChanges: Int
        /// Points between the bottom of the visible area and the end of the
        /// transcript once the replay settled.
        var distanceFromBottomAfterSettle: Double?
        var atTailAfterSettle: Bool?
    }

    struct Loss: Codable {
        var generation: Int
        var reason: String
    }

    struct Selection: Codable {
        var made: Bool
        var madeBy: String?
        var text: String?
        var checks: Int
        var losses: [Loss]
        var intactAtEnd: Bool?
    }

    struct Fidelity: Codable {
        var rows: Int
        var ordered: Bool
        var textViewsExpected: Int
        var textViewsFound: Int
        var textsEqual: Bool
        var firstMismatch: String?
        var linksExpected: Int
        var linksFound: Int
        var linksEqual: Bool
        var disallowedLinks: Int
        var attachments: Int
        /// Tables are SwiftUI `Text` in a `Grid`, not text views; their cells
        /// are compared at the parser level only.
        var tablesNotInspected: Int
        /// The transcript's scroll geometry when the screen was read.
        var transcript: String?
    }

    struct Copy: Codable {
        var checkpoint: String
        var expectedUTF8: Int
        var pasteboardUTF8: Int?
        var probeUTF8: Int?
        var equal: Bool
        var probeEqual: Bool
        var firstDifference: Int?
    }

    func makeHeadline() -> String {
        func ms(_ value: Double) -> String { String(format: "%.1f", value) }
        var parts = [
            workload, mode, probes ? "probes" : "no-probes",
            "update p95 \(ms(turns.update.p95))ms",
            "missed \(String(format: "%.1f", frames.missedPercent))%",
            "fresh p95 \(ms(freshness.fromScheduled.p95))ms",
            "settled \(freshness.settledMs.map(ms) ?? "-")ms",
            "peak +\(memory.peakIncrease / 1_048_576)MiB",
            "fidelity \(fidelity.textsEqual && fidelity.linksEqual ? "ok" : "MISMATCH")",
        ]
        if selection.made { parts.append("selection \(selection.losses.isEmpty ? "kept" : "lost@\(selection.losses[0].generation)")") }
        if viewport.tracked { parts.append("drift \(ms(viewport.maxDriftPt))pt") }
        if !fidelity.textsEqual, let transcript = fidelity.transcript { parts.append("transcript " + transcript) }
        for copy in copies { parts.append("copy \(copy.checkpoint) \(copy.equal ? "ok" : "MISMATCH")") }
        return parts.joined(separator: " | ")
    }

    /// Writes to Documents/replay and returns the path.
    func write() -> String {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("replay", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = [workload, mode, probes ? "probes" : "noprobes", run].joined(separator: "_") + ".json"
        let url = directory.appendingPathComponent(name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: url)
        return url.path
    }
}

private extension ProcessInfo.ThermalState {
    var name: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
