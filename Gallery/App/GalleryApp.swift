import ChatCore
import ChatUI
import SwiftUI
import UIKit

/// ChatKit on its own: no Latch, no Overlord, no speech service and no
/// connection. `GalleryHost` stands in for the host app.
///
/// Launch arguments pick what is shown:
///
///     -scenario <GalleryScenario>   defaults to a list to choose from
///     -controls                     buttons for what happens on the host's side
///     -theme custom                 a host app's own faces and colors
///     -width <points>               the conversation in a narrower column
///     -readingDrift <scenario>  paused reading replay; see `ReadingDriftOptions`
///     -replay <workload>            a streaming replay; see `ReplayOptions`
///     -identityCheck                selection and identity checks; see `IdentityCheckOptions`
@main
struct GalleryApp: App {
    private let arguments = ProcessInfo.processInfo.arguments

    var body: some Scene {
        WindowGroup {
            if arguments.contains("-readingDriftMatrix") {
                ReadingDriftMatrix()
            } else if arguments.contains("-readingSourceMatrix") {
                ReadingDriftMatrix(options: ReadingDriftOptions.sourceMatrix)
            } else if let drift = ReadingDriftOptions(arguments) {
                ReadingDriftScreen(options: drift)
            } else if let replay = ReplayOptions(arguments) {
                ReplayScreen(options: replay)
            } else if let identity = IdentityCheckOptions(arguments) {
                IdentityCheckScreen(options: identity)
            } else if let index = arguments.firstIndex(of: "-scenario"), index + 1 < arguments.count,
               let scenario = GalleryScenario(rawValue: arguments[index + 1]) {
                GalleryScreen(scenario: scenario, showsControls: arguments.contains("-controls"))
            } else {
                NavigationStack {
                    List(GalleryScenario.allCases, id: \.self) { scenario in
                        NavigationLink(scenario.rawValue) { GalleryScreen(scenario: scenario, showsControls: true) }
                    }
                    .navigationTitle("ChatKit")
                }
            }
        }
    }
}

struct GalleryScreen: View {
    let showsControls: Bool
    @State private var host: GalleryHost
    @State private var pasteboardText = ""
    @State private var promptActions = ""
    private let checksPasteboard = ProcessInfo.processInfo.arguments.contains("-checkPasteboard")
    private let checksDraftActions = ProcessInfo.processInfo.arguments.contains("-checkDraftActions")

    init(scenario: GalleryScenario, showsControls: Bool = false) {
        self.showsControls = showsControls
        _host = State(initialValue: GalleryHost(
            scenario,
            draft: Self.argument("-draft") ?? "",
            draftConflict: Self.argument("-draftConflict").flatMap(GalleryHost.DraftConflict.init(rawValue:))
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsControls { controls }
            conversation
                .frame(maxWidth: Self.argument("-width").flatMap(Double.init).map { CGFloat($0) } ?? .infinity)
                .frame(maxWidth: .infinity)
        }
        .task {
            guard checksPasteboard else { return }
            let pasteboard = UIPasteboard.general
            pasteboard.string = "uncopied"
            var changeCount = pasteboard.changeCount
            pasteboardText = "uncopied"
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if pasteboard.changeCount != changeCount {
                    changeCount = pasteboard.changeCount
                    pasteboardText = pasteboard.string ?? ""
                }
            }
        }
    }

    @ViewBuilder
    private var conversation: some View {
        let conversation = ChatConversation(
            snapshot: host.snapshot,
            draft: $host.draft,
            quote: $host.quote,
            onIntent: host.handle
        )
        if Self.argument("-theme") == "custom" {
            conversation
                .chatTypography(ChatTypography(
                    body: .init(regular: "Georgia", medium: "Georgia", semibold: "Georgia-Bold", bold: "Georgia-Bold"),
                    monospace: .init(regular: "Courier", medium: "Courier", bold: "Courier-Bold")
                ))
                .chatColors(ChatColors(accent: .purple, attention: .pink))
        } else {
            conversation
        }
    }

    private func schedule(_ event: GalleryHost.Event) {
        Task {
            try? await Task.sleep(for: .seconds(20))
            host.happen(event)
        }
    }

    private static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    // XCUITest cannot invoke UIKit custom actions. Exercise the actions
    // exported by the on-screen prompt's accessibility element.
    private func invokePromptAccessibilityAction() {
        func findPrompt(in view: UIView) -> UITextView? {
            if let textView = view as? UITextView, textView.attributedText.string == "Copy the **original** prompt." {
                return textView
            }
            return view.subviews.lazy.compactMap(findPrompt).first
        }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let prompt = windows.lazy.compactMap(findPrompt).first else {
            promptActions = "Prompt text view missing"
            return
        }
        guard prompt.isAccessibilityElement else {
            promptActions = "Prompt text view is outside accessibility"
            return
        }
        let actions = prompt.accessibilityCustomActions ?? []
        let handled = actions.first { $0.name == "Use as draft" }.map { $0.actionHandler?($0) ?? false } ?? false
        promptActions = actions.isEmpty ? "No custom actions" : actions.map(\.name).joined(separator: ", ")
        if handled { promptActions += " (handled)" }
    }

    /// What the host app's side of the conversation does, and what it heard.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 2) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(GalleryHost.Event.allCases, id: \.self) { event in
                        Button(event.rawValue) { host.happen(event) }
                            .accessibilityIdentifier("host." + event.rawValue)
                    }
                }
            }
            .scrollIndicators(.hidden)
            Text(host.log.isEmpty ? "no intents" : host.log.joined(separator: " | "))
                .accessibilityIdentifier("host.log")
            Text("draft: " + host.draft)
                .accessibilityIdentifier("host.draft")
            Text("quote: " + (host.quote.map { GalleryHost.escaped($0.text) } ?? ""))
                .accessibilityIdentifier("host.quote")
            if checksPasteboard {
                HStack {
                    Button("Phase") { host.togglePhaseForActionCheck() }
                        .accessibilityIdentifier("host.togglePhase")
                    Button("Lose access soon") { schedule(.loseAccess) }
                        .accessibilityIdentifier("host.scheduleLoseAccess")
                    Button("Switch soon") { schedule(.switchChat) }
                        .accessibilityIdentifier("host.scheduleSwitchChat")
                }
                Text("pasteboard: " + GalleryHost.escaped(pasteboardText))
                    .accessibilityIdentifier("host.pasteboard")
            }
            if checksDraftActions {
                HStack {
                    Button("Disable reuse soon") {
                        Task {
                            try? await Task.sleep(for: .seconds(18))
                            host.disableDraftReuse()
                        }
                    }
                    .accessibilityIdentifier("host.scheduleDisableDraftReuse")
                    Button("Invoke prompt action", action: invokePromptAccessibilityAction)
                        .accessibilityIdentifier("host.invokePromptAction")
                }
                Text(host.snapshot.messageActions.useAsDraft.isEnabled ? "Reuse enabled" : "Reuse off")
                    .accessibilityIdentifier("host.draftReusePolicy")
                if !promptActions.isEmpty {
                    Text(promptActions).accessibilityIdentifier("host.promptActions")
                }
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .padding(6)
        .background(.yellow.opacity(0.2))
    }
}

#Preview("Idle") { GalleryScreen(scenario: .idle) }
#Preview("Working") { GalleryScreen(scenario: .working) }
#Preview("Question") { GalleryScreen(scenario: .question) }
#Preview("Form") { GalleryScreen(scenario: .form) }
#Preview("Files") { GalleryScreen(scenario: .files) }
#Preview("Read only") { GalleryScreen(scenario: .readOnly) }
#Preview("Minimal") { GalleryScreen(scenario: .minimal) }
#Preview("Quoting") { GalleryScreen(scenario: .quoting) }
#Preview("Queue") { GalleryScreen(scenario: .queueMany) }
#Preview("Steering") { GalleryScreen(scenario: .steering) }
#Preview("Queue and request") { GalleryScreen(scenario: .queueRequest) }
