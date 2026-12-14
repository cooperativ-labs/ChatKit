#!/usr/bin/env swift
// Summarises the gallery's streaming replay reports against the coo:1503
// proposal's targets. Each figure is the median over runs; warmup runs are
// left out.
//
//   swift Scripts/replay-report.swift <directory of report JSON>... > summary.md
//
// Targets, never measurements:
//   update turn p95 < half the observed frame budget, missed refreshes < 1 %,
//   source-to-display p95 < 100 ms while snapshots arrive, settled < 250 ms,
//   retained growth after ten open/close cycles < 2 MiB, drift <= 1 pt and no
//   forced jumps while reading away, no selection lost, and settled text,
//   links and copied code equal to one-shot ChatMarkdown.

import Foundation

struct Summary: Decodable { var count: Int; var total: Double; var p50: Double; var p95: Double; var p99: Double; var max: Double }

struct Report: Decodable {
    struct Environment: Decodable {
        var model: String; var system: String; var simulator: Bool; var configuration: String
        var maximumFramesPerSecond: Int; var observedFrameMs: Double; var windowWidth: Double
        var thermalAtStart: String; var thermalAtEnd: String; var lowPowerMode: Bool
    }
    struct Schedule: Decodable { var snapshots: Int; var applied: Int; var lateBy: Summary; var scheduledDurationMs: Double; var wallDurationMs: Double }
    struct Turns: Decodable { var all: Summary; var update: Summary }
    struct Frames: Decodable { var expectedMs: Double; var missedPercent: Double; var hitches: Int; var intervals: Summary }
    struct Freshness: Decodable { var estimated: Bool; var fromScheduled: Summary; var settledMs: Double?; var neverDrawn: Int; var catchUpAfterLastStepMs: Double? }
    struct Cycles: Decodable { var count: Int; var baseline: UInt64; var afterEach: [UInt64]; var tenSecondsAfterLast: UInt64 }
    struct Memory: Decodable { var baseline: UInt64; var peak: UInt64; var peakIncrease: UInt64; var end: UInt64; var cycles: Cycles? }
    struct Viewport: Decodable { var tracked: Bool; var samples: Int; var maxDriftPt: Double; var forcedJumps: Int; var openingIdentityChanges: Int; var atTailAfterSettle: Bool?; var distanceFromBottomAfterSettle: Double? }
    struct Loss: Decodable { var generation: Int; var reason: String }
    struct Selection: Decodable { var made: Bool; var madeBy: String?; var checks: Int; var losses: [Loss]; var intactAtEnd: Bool? }
    struct Fidelity: Decodable {
        var rows: Int; var textViewsExpected: Int; var textViewsFound: Int; var textsEqual: Bool; var firstMismatch: String?
        var linksEqual: Bool; var disallowedLinks: Int; var attachments: Int; var tablesNotInspected: Int
    }
    struct Copy: Decodable { var checkpoint: String; var expectedUTF8: Int; var pasteboardUTF8: Int?; var equal: Bool; var probeEqual: Bool }

    var workload: String; var workloadDigest: String; var mode: String; var probes: Bool; var run: String; var revision: String
    var environment: Environment; var schedule: Schedule; var stages: [String: Summary]; var stagesPerUpdateTurn: [String: Summary]
    var parseBytesMax: Int; var turns: Turns; var frames: Frames; var freshness: Freshness; var memory: Memory
    var viewport: Viewport; var selection: Selection; var fidelity: Fidelity; var copies: [Copy]
}

let directories = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
let files = directories.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
var reports: [Report] = []
for file in files where file.pathExtension == "json" {
    do { reports.append(try JSONDecoder().decode(Report.self, from: Data(contentsOf: file))) }
    catch { FileHandle.standardError.write("skipped \(file.lastPathComponent): \(error)\n".data(using: .utf8)!) }
}
let measured = reports.filter { !$0.run.hasSuffix(".warmup") && !$0.run.hasSuffix(".cycles") }
let cycles = reports.filter { $0.run.hasSuffix(".cycles") }

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}
func f(_ value: Double, _ digits: Int = 1) -> String { value.isNaN ? "–" : String(format: "%.\(digits)f", value) }
func mib(_ bytes: Double) -> String { f(bytes / 1_048_576) }
func mark(_ pass: Bool) -> String { pass ? "pass" : "**miss**" }

let device: (Report) -> String = { r in "\(r.environment.model) · \(r.environment.system)\(r.environment.simulator ? " (Simulator)" : "") · \(r.environment.configuration) · \(Int(r.environment.windowWidth)) pt" }
let devices = Array(Set(reports.map(device))).sorted()
let order = ["mixed-paced", "mixed-burst", "fence-closed", "fence-open", "fence-crlf", "fence-crlf-split", "mixed-correction",
             "structure-edits", "conversation-switch", "access-loss", "stale-result", "corpus-characters", "corpus-scalars", "table-large"]
func sortKey(_ workload: String) -> Int { order.firstIndex(of: workload) ?? order.count }

print("# Streaming replay results\n")
print("Revisions: \(Set(reports.map(\.revision)).sorted().joined(separator: ", ")). Each figure is the median over the runs in its group (the Runs column); warmups are excluded.")
print("Targets come from the proposal and are not measurements. \"Fresh\" is due-to-first-frame for each snapshot; \"update\" is a main run loop turn that applied or drew one.\n")

for name in devices {
    let group = measured.filter { device($0) == name }
    guard let any = group.first else { continue }
    let frame = median(group.map(\.frames.expectedMs))
    print("## \(name)\n")
    print("Refresh \(any.environment.maximumFramesPerSecond) Hz max, observed frame \(f(frame, 2)) ms, so the update target is p95 < \(f(frame / 2, 2)) ms. Thermal \(Set(group.map(\.environment.thermalAtStart)).sorted().joined(separator: "/")) → \(Set(group.map(\.environment.thermalAtEnd)).sorted().joined(separator: "/")).\n")

    print("### Responsiveness and freshness (following, probes on)\n")
    print("| Workload | Runs | Update p50/p95/p99 ms | Missed % | Hitches | Fresh p50/p95/p99 ms | Settled ms | Wall / scheduled s | Peak +MiB | Frame | Fresh | Settled |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    let workloads = Array(Set(group.map(\.workload))).sorted { sortKey($0) < sortKey($1) }
    for workload in workloads {
        let runs = group.filter { $0.workload == workload && $0.mode == "following" && $0.probes }
        guard !runs.isEmpty else { continue }
        let p50 = median(runs.map(\.turns.update.p50)), p95 = median(runs.map(\.turns.update.p95)), p99 = median(runs.map(\.turns.update.p99))
        let missed = median(runs.map(\.frames.missedPercent))
        let fresh = (median(runs.map(\.freshness.fromScheduled.p50)), median(runs.map(\.freshness.fromScheduled.p95)), median(runs.map(\.freshness.fromScheduled.p99)))
        let settled = median(runs.compactMap(\.freshness.settledMs))
        let wall = median(runs.map(\.schedule.wallDurationMs)) / 1000, scheduled = median(runs.map(\.schedule.scheduledDurationMs)) / 1000
        print("| \(workload) | \(runs.count) | \(f(p50, 2)) / \(f(p95, 2)) / \(f(p99, 2)) | \(f(missed)) | \(f(median(runs.map { Double($0.frames.hitches) }), 0)) | \(f(fresh.0)) / \(f(fresh.1)) / \(f(fresh.2)) | \(f(settled)) | \(f(wall)) / \(f(scheduled)) | \(mib(median(runs.map { Double($0.memory.peakIncrease) }))) | \(mark(p95 < frame / 2 && missed < 1)) | \(mark(fresh.1 < 100)) | \(mark(settled < 250)) |")
    }

    print("\n### Where an update turn goes (following, probes on, median of per-run p95 ms per turn)\n")
    // "commit" is the main-actor match of a snapshot parsed off it; a
    // renderer without one reports nothing there.
    let stages = ["parse", "commit", "inline", "compare", "attributed", "assign", "sizing", "textLayout", "other"]
    print("| Workload | " + stages.joined(separator: " | ") + " | Largest parse KB |")
    print("|---|" + stages.map { _ in "---" }.joined(separator: "|") + "|---|")
    for workload in workloads {
        let runs = group.filter { $0.workload == workload && $0.mode == "following" && $0.probes }
        guard !runs.isEmpty else { continue }
        let cells = stages.map { stage in f(median(runs.compactMap { $0.stagesPerUpdateTurn[stage]?.p95 }), 2) }
        print("| \(workload) | " + cells.joined(separator: " | ") + " | \(f(median(runs.map { Double($0.parseBytesMax) }) / 1024)) |")
    }

    let overhead = Array(Set(group.filter { !$0.probes }.map(\.workload))).sorted { sortKey($0) < sortKey($1) }
    if !overhead.isEmpty {
        print("\n### Probe overhead (following)\n")
        print("| Workload | Update p95 ms with / without probes | Missed % with / without |")
        print("|---|---|---|")
        for workload in overhead {
            let on = group.filter { $0.workload == workload && $0.mode == "following" && $0.probes }
            let off = group.filter { $0.workload == workload && $0.mode == "following" && !$0.probes }
            print("| \(workload) | \(f(median(on.map(\.turns.update.p95)), 2)) / \(f(median(off.map(\.turns.update.p95)), 2)) | \(f(median(on.map(\.frames.missedPercent)))) / \(f(median(off.map(\.frames.missedPercent)))) |")
        }
    }

    print("\n### Stability, selection and fidelity\n")
    print("| Workload | Mode | Runs | Selection kept | First loss | Opening view replaced | Drift pt | Jumps | At tail | Texts | Links | Attachments | Copy |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for workload in workloads {
        for mode in ["following", "selected", "away"] {
            let runs = group.filter { $0.workload == workload && $0.mode == mode && $0.probes }
            guard !runs.isEmpty else { continue }
            let made = runs.filter(\.selection.made)
            let kept = made.filter(\.selection.losses.isEmpty).count
            let loss = made.compactMap(\.selection.losses.first).first.map { "g\($0.generation): \($0.reason)" } ?? "–"
            let texts = runs.filter(\.fidelity.textsEqual).count, links = runs.filter(\.fidelity.linksEqual).count
            let attachments = runs.map(\.fidelity.attachments).reduce(0, +) + runs.map(\.fidelity.disallowedLinks).reduce(0, +)
            let copies = runs.flatMap(\.copies)
            let copy = copies.isEmpty ? "–" : "\(copies.filter(\.equal).count)/\(copies.count)"
            let tail = runs.compactMap(\.viewport.atTailAfterSettle)
            let drift = mode == "away" ? f(median(runs.map(\.viewport.maxDriftPt))) : "–"
            let jumps = mode == "away" ? f(median(runs.map { Double($0.viewport.forcedJumps) }), 0) : "–"
            print("| \(workload) | \(mode) | \(runs.count) | \(made.isEmpty ? "–" : "\(kept)/\(made.count)") | \(loss) | \(runs.map(\.viewport.openingIdentityChanges).reduce(0, +)) | \(drift) | \(jumps) | \(tail.isEmpty ? "–" : "\(tail.filter { $0 }.count)/\(tail.count)") | \(texts)/\(runs.count) | \(links)/\(runs.count) | \(attachments) | \(copy) |")
        }
    }
    let mismatches = group.compactMap { r in r.fidelity.firstMismatch.map { "\(r.workload) \(r.mode) \(r.run): \($0)" } }
    if !mismatches.isEmpty {
        print("\nText mismatches:\n")
        for line in mismatches.prefix(10) { print("- \(line)") }
    }

    let memory = cycles.filter { device($0) == name }
    for report in memory {
        guard let c = report.memory.cycles else { continue }
        let growth = Double(Int64(c.tenSecondsAfterLast) - Int64(c.baseline))
        print("\n### Memory over \(c.count) open/close cycles of \(report.workload)\n")
        print("Baseline \(mib(Double(c.baseline))) MiB, after each cycle " + c.afterEach.map { mib(Double($0)) }.joined(separator: ", ") + " MiB, ten seconds after the last \(mib(Double(c.tenSecondsAfterLast))) MiB: growth \(mib(growth)) MiB against a < 2 MiB target (\(mark(growth < 2 * 1_048_576))).")
    }
    print("")
}

print("Workload digests: " + Dictionary(reports.map { ($0.workload, $0.workloadDigest) }, uniquingKeysWith: { a, _ in a })
    .sorted { sortKey($0.key) < sortKey($1.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
