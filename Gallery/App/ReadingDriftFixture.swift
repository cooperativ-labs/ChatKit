import ChatCore
import SwiftUI
import UIKit

struct ReadingDriftOptions {
    enum Scenario: String, CaseIterable {
        case local, fetched, repeatedHint, regroup, preview, footer, reflow, streaming, concurrent
        case columnRoundTrip, dynamicType, growth, rotation, horizontalPan
    }

    enum Target: String {
        case code, prose, activity

        var marker: String {
            switch self {
            case .code: ReadingDriftFixture.codeMarker
            case .prose: ReadingDriftFixture.proseMarker
            case .activity: ReadingDriftFixture.activityMarker
            }
        }
    }

    let scenario: Scenario
    let customFont: Bool
    let target: Target
    /// `-driftStream`: the tail streams all the time, without a measurement.
    var streamsFromLaunch = false

    static let matrix = [
        Self(.local), Self(.fetched), Self(.repeatedHint),
        Self(.regroup, target: .activity), Self(.regroup, target: .prose),
        Self(.preview), Self(.footer), Self(.reflow, target: .prose),
        Self(.streaming), Self(.concurrent),
        Self(.local, customFont: true), Self(.reflow, target: .prose, customFont: true)
    ]

    static let sourceMatrix = [false, true].flatMap { custom in
        [
            Self(.columnRoundTrip, target: .prose, customFont: custom),
            Self(.dynamicType, customFont: custom),
            Self(.dynamicType, target: .prose, customFont: custom),
            Self(.growth, customFont: custom),
            Self(.growth, target: .prose, customFont: custom),
        ]
    }

    private init(_ scenario: Scenario, target: Target = .code, customFont: Bool = false) {
        self.scenario = scenario
        self.target = target
        self.customFont = customFont
    }

    init?(_ arguments: [String]) {
        guard let flag = arguments.firstIndex(of: "-readingDrift"),
              let value = arguments.dropFirst(flag + 1).first,
              let scenario = Scenario(rawValue: value) else { return nil }
        let target: Target = arguments.contains("-driftActivity") ? .activity
            : arguments.contains("-driftProse") ? .prose : .code
        self.init(scenario, target: target, customFont: arguments.contains("-driftCustomFont"))
        streamsFromLaunch = arguments.contains("-driftStream")
    }

}

/// Synthetic history with no clock, network or host dependencies.
struct ReadingDriftFixture {
    static let activityMarker = "tool-1"
    static let codeMarker = "LINE_087"
    static let proseMarker = "PROSE_ANCHOR"
    private static let prose = Array(repeating: "A measured reading position follows the same source character when this paragraph wraps.", count: 4).joined(separator: " ")
        + " " + proseMarker + " remains the measurement point after a width change."
    private static let code = (1...180).map {
        String(format: "LINE_%03d  let argument = fixture.readingPoint(index: %d, preserveHorizontalPosition: true)", $0, $0)
    }.joined(separator: "\n")
    private static let history = (0..<100).map { index in
        ChatTurn(id: "history-\(index)", prompt: ChatMessage(id: "prompt-\(index)", role: .user, text: "History \(index)"),
                 entries: [.message(ChatMessage(id: "reply-\(index)", role: .assistant,
                                                text: String(repeating: "Historical reply \(index). ", count: 1 + index % 9)))])
    }
    private static let tools = [
        ChatTool(id: activityMarker, name: "Read", summary: "Read the fixture", status: .succeeded),
        ChatTool(id: "tool-2", name: "Grep", summary: "Check the fixture", status: .succeeded)
    ]

    var start = 50
    var hint: String?
    var regrouped = false
    var previewStage = 0
    var request = false
    var generation = 0
    var internalGrowth = false

    @MainActor
    func snapshot() -> ChatSnapshot {
        var turns = Array(Self.history[start...])
        let groups: [ChatEntry] = regrouped
            ? Self.tools.map { .activity(ChatActivityGroup(id: $0.id, tools: [$0])) }
            : [.activity(ChatActivityGroup(id: Self.tools[0].id, tools: Self.tools))]
        let growth = internalGrowth ? String(repeating: "A paragraph inserted above the reading point. ", count: 15) + "\n\n" : ""
        turns.append(ChatTurn(id: "reading-turn", entries: groups + [
            .message(ChatMessage(id: "prose", role: .assistant, text: growth + Self.prose)),
            .message(ChatMessage(id: "code", role: .assistant, text: growth + "```swift\n" + Self.code + "\n```"))
        ]))
        let lines = generation == 0 ? 1 : (generation % 20 < 12 ? 2 + generation % 20 : 2)
        turns.append(ChatTurn(id: "tail", entries: [
            .message(ChatMessage(id: "stream", role: .assistant,
                                 text: "Streaming fixture \(generation)\n\n" + String(repeating: "Incremental reply.\n\n", count: lines)))
        ], isNewest: true))

        let items: [ChatAttachmentPreview] = previewStage == 0 ? [] : [
            .init(id: "preview", name: "fixture.png", kind: .image,
                  thumbnail: previewStage == 2 ? Self.thumbnail : nil)
        ]
        var snapshot = ChatSnapshot(conversationID: "reading-drift", phase: .working, turns: turns,
                                    paging: ChatPaging(earlier: start == 0 ? .none : .onHost,
                                                       tailID: "stream", prependAnchorID: hint),
                                    input: .composer(ChatComposerState(attachments: .init(items: items))))
        if request {
            snapshot.offWindowPendingRequest = ChatRequest(
                id: "request-row", requestID: "request", kind: .command,
                prompt: "May I run the fixture command after checking all historical entries?",
                details: [.init(id: "command", content: .code("swift test --filter ReadingDrift"))],
                isAwaitingAnswer: true, answering: .enabled,
                options: [.init(id: "allow", label: "Allow once"), .init(id: "deny", label: "Deny with feedback", needs: .text)]
            )
        }
        return snapshot
    }

    @MainActor private static let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 48)).image {
        UIColor.systemIndigo.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 80, height: 48))
    }.pngData()
}
