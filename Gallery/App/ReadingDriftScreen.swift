import ChatCore
@_spi(ChatReplay) import ChatUI
import SwiftUI
import UIKit

struct ReadingDriftMatrix: View {
    @State private var index = 0
    var options = ReadingDriftOptions.matrix

    var body: some View {
        ReadingDriftScreen(options: options[index], advance: index + 1 < options.count ? {
            index += 1
        } : nil)
        .id(index)
    }
}

struct ReadingDriftScreen: View {
    private enum ReplayError: LocalizedError {
        case horizontalPanDidNotSettle

        var errorDescription: String? { "Horizontal pan did not settle" }
    }

    private struct Event: Encodable {
        let name: String
        let milliseconds: Double
        let generation: Int
    }

    private struct Report: Encodable {
        let scenario: String
        let os: String
        let device: String
        let contentSize: String
        let fontConfiguration: String
        let readingCharacterOffset: Int?
        let reference: ReadingDriftProbe.Frame
        let events: [Event]
        let frames: [ReadingDriftProbe.Frame]
        let checkpoints: [ReadingDriftProbe.Frame]
        let unavailableFrameTimes: [Double]
        let settled: ReadingDriftProbe.Frame?
        let settledMilliseconds: Double
        let peakDrift: CGFloat?
        let settledDrift: CGFloat?
        let settledClampResidual: CGFloat?
        let settledReadingCharacterDrift: CGFloat?
    }

    let options: ReadingDriftOptions
    let advance: (() -> Void)?
    @State private var probe: ReadingDriftProbe
    @State private var fixture: ReadingDriftFixture
    @State private var draft = "Fixture draft"
    @State private var status = "Scroll away from latest"
    @State private var running = false
    @State private var scenarioApplied = false
    @State private var widthFraction: CGFloat?
    @Environment(\.dynamicTypeSize) private var inheritedTypeSize
    @State private var typeSize: DynamicTypeSize?
    @State private var checkpoints: [ReadingDriftProbe.Frame] = []
    @State private var events: [Event] = []
    @State private var generation = 0
    @State private var replay: Task<Void, Never>?

    init(options: ReadingDriftOptions, advance: (() -> Void)? = nil) {
        self.options = options
        self.advance = advance
        _fixture = State(initialValue: ReadingDriftFixture(
            hint: options.scenario == .repeatedHint ? "prompt-50" : nil
        ))
        _probe = State(initialValue: ReadingDriftProbe(marker: options.target.marker))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(status)
                    .lineLimit(1)
                    .accessibilityIdentifier("drift.status")
                    .accessibilityValue(options.scenario.rawValue + " / " + options.target.rawValue)
                Spacer()
                Button("Measure") {
                    replay = Task { await run() }
                }
                .disabled(running || scenarioApplied)
                .accessibilityIdentifier("drift.measure")
                if let advance {
                    Button("Next", action: advance)
                        .disabled(running)
                        .accessibilityIdentifier("drift.next")
                }
            }
            .font(.system(size: 12))
            .padding(8)
            .background {
                ReadingDriftWindow { probe.window = $0 }
            }
            transcript
                .dynamicTypeSize(typeSize ?? inheritedTypeSize)
                .frame(width: widthFraction.map { max(160, (probe.window?.bounds.width ?? 390) * $0) })
                .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { _ in
            if running, scenarioApplied, options.scenario == .rotation { mark("windowResized") }
        }
        .task {
            guard options.streamsFromLaunch else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                fixture.generation += 1
            }
        }
        .onDisappear {
            replay?.cancel()
            probe.stopRecording()
        }
    }

    @ViewBuilder private var transcript: some View {
        if options.target == .activity {
            conversation.chatReplayActivityGeometry(id: ReadingDriftFixture.activityMarker) { [weak probe] marker in
                probe?.activityView = marker
            }
        } else {
            conversation
        }
    }

    @ViewBuilder private var conversation: some View {
        let view = ChatConversation(snapshot: fixture.snapshot(), draft: $draft, onIntent: { _ in })
        if options.customFont {
            view.chatTypography(ChatTypography(
                body: .init(regular: "Georgia", medium: "Georgia", semibold: "Georgia-Bold", bold: "Georgia-Bold"),
                monospace: .init(regular: "Courier", medium: "Courier", bold: "Courier-Bold")
            ))
        } else {
            view
        }
    }

    @MainActor private func run() async {
        guard !running, !scenarioApplied else { return }
        running = true
        defer {
            running = false
            probe.stopRecording()
        }
        do {
            // A real drag must already have released tail follow. Seed after
            // deceleration, then confirm the guide before applying any event.
            status = "Positioning"
            for _ in 0..<4 {
                guard probe.positionAtGuide() else {
                    status = "Target unavailable"
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
                if let relativeY = probe.read()?.relativeY, abs(relativeY - 32) <= 1 { break }
            }
            probe.identifyReadingCharacter()
            guard let reference = probe.read(), let startY = reference.relativeY,
                  reference.visible, abs(startY - 32) <= 1 else {
                status = "Guide unavailable"
                return
            }
            status = "Measuring"
            probe.startRecording { generation }
            try await Task.sleep(for: .milliseconds(100))
            scenarioApplied = true
            try await applyScenario()
            try await Task.sleep(for: .milliseconds(550))
            let settledMilliseconds = probe.elapsed
            let settled = probe.read(milliseconds: settledMilliseconds, generation: generation)
            probe.stopRecording()
            let measured = probe.frames.filter { $0.milliseconds >= (events.first?.milliseconds ?? 0) }
            let report = Report(
                scenario: options.scenario.rawValue,
                os: UIDevice.current.systemVersion,
                device: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? UIDevice.current.model,
                contentSize: probe.window?.traitCollection.preferredContentSizeCategory.rawValue ?? "unknown",
                fontConfiguration: options.customFont ? "Georgia/Courier" : "system",
                readingCharacterOffset: probe.readingCharacterOffset,
                reference: reference, events: events, frames: probe.frames, checkpoints: checkpoints,
                unavailableFrameTimes: probe.unavailableFrameTimes, settled: settled,
                settledMilliseconds: settledMilliseconds,
                peakDrift: (measured + [settled].compactMap { $0 }).compactMap { $0.relativeY.map { abs($0 - startY) } }.max(),
                settledDrift: settled?.relativeY.map { $0 - startY },
                settledClampResidual: settled?.clampResidual(from: startY),
                settledReadingCharacterDrift: settled.flatMap { frame in
                    frame.readingCharacterTop.map { $0 - frame.viewport.minY - startY }
                }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let font = options.customFont ? "custom" : "system"
            let name = "reading-drift-\(options.scenario.rawValue)-\(options.target.rawValue)-\(font).json"
            let destination = URL.documentsDirectory.appendingPathComponent(name)
            try encoder.encode(report).write(to: destination, options: .atomic)
            status = "Recorded"
        } catch is CancellationError {
            status = "Cancelled"
        } catch {
            status = "Report failed: " + error.localizedDescription
        }
    }

    @MainActor private func applyScenario() async throws {
        switch options.scenario {
        case .local:
            prepend("local", hint: "prompt-50")
        case .fetched, .repeatedHint:
            mark("fetchStarted")
            try await Task.sleep(for: .milliseconds(250))
            prepend("fetchCompleted", hint: "prompt-50")
        case .regroup:
            mark("splitGroup")
            fixture.regrouped = true
        case .preview:
            mark("stagePreview")
            fixture.previewStage = 1
            try await Task.sleep(for: .milliseconds(250))
            mark("decodePreview")
            fixture.previewStage = 2
        case .footer:
            mark("requestReplacesComposer")
            fixture.request = true
            try await Task.sleep(for: .milliseconds(550))
            mark("requestClears")
            fixture.request = false
        case .reflow:
            mark("narrowColumn")
            widthFraction = 0.72
        case .columnRoundTrip:
            let widths: [(String, CGFloat?)] = [("halfWidth", 0.5), ("thirdWidth", 1.0 / 3), ("fullWidth", nil)]
            for (name, width) in widths {
                mark(name)
                widthFraction = width
                try await checkpoint()
            }
        case .dynamicType:
            mark("accessibility3")
            typeSize = .accessibility3
            try await checkpoint()
            mark("large")
            typeSize = .large
            try await checkpoint()
        case .rotation:
            mark("externalInteraction")
            try await Task.sleep(for: .seconds(13))
        case .horizontalPan:
            mark("externalInteraction")
            var previous: CGFloat?
            var panned = false
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(250))
                let offset = probe.settledHorizontalOffset()
                if let offset, let previous, abs(offset) > 10, abs(offset - previous) <= 0.5 {
                    captureCheckpoint()
                    mark("growAfterPan")
                    fixture.internalGrowth = true
                    panned = true
                    break
                }
                previous = offset
            }
            if !panned { throw ReplayError.horizontalPanDidNotSettle }
        case .streaming, .concurrent, .growth:
            let clock = ContinuousClock()
            let start = clock.now
            for index in 1...100 {
                try await clock.sleep(until: start.advanced(by: .milliseconds(50 * index)))
                mark("stream")
                fixture.generation = index
                if index == 20, options.scenario == .concurrent {
                    prepend("prependDuringStreaming", hint: "prompt-50")
                }
                if options.scenario == .growth {
                    switch index {
                    case 20:
                        mark("growAboveAnchor")
                        fixture.internalGrowth = true
                    case 50, 90:
                        captureCheckpoint()
                    case 60:
                        mark("shrinkAboveAnchor")
                        fixture.internalGrowth = false
                    default: break
                    }
                }
            }
        }
    }

    private func checkpoint() async throws {
        try await Task.sleep(for: .milliseconds(550))
        captureCheckpoint()
    }

    private func captureCheckpoint() {
        if let frame = probe.read(milliseconds: probe.elapsed, generation: generation) { checkpoints.append(frame) }
    }

    private func mark(_ name: String) {
        generation += 1
        events.append(Event(name: name, milliseconds: probe.elapsed, generation: generation))
    }

    private func prepend(_ name: String, hint: String) {
        mark(name)
        fixture.start -= 25
        fixture.hint = hint
    }
}

private struct ReadingDriftWindow: UIViewRepresentable {
    let resolve: (UIWindow?) -> Void

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.resolve = resolve
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ uiView: Marker, context: Context) {}

    final class Marker: UIView {
        var resolve: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolve?(window)
        }
    }
}
