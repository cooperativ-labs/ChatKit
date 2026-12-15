import ChatCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ChatActivityDisclosure: View {
    let group: ChatActivityGroup
    let inspection: ChatActivityInspection
    let paged: Bool
    let onInspect: () -> Void
    #if os(iOS)
    @Environment(\.chatActivityGeometryProbe) private var geometryProbe
    #endif

    var body: some View {
        let tally = ChatActivityTally(tools: group.tools)
        let single = group.tools.count == 1 ? group.tools.first : nil
        let scope = ChatActivityInspection.Scope.run(group)
        ChatActivityPanel(
            scope: scope, inspection: inspection, tally: tally, detailCount: group.tools.count, paged: paged,
            title: single?.descriptor.title, status: single?.status.displayLabel, toolID: single?.id,
            symbol: single.map { toolSymbol($0.status) } ?? groupSymbol(tally),
            readingHeaderRowID: group.id,
            offersFailureFilter: single == nil,
            firstFailedCall: { group.tools.first { $0.status == .failed }?.id },
            onInspect: onInspect
        ) { limit in
            ForEach(group.tools.prefix(limit)) { tool in
                toolRow(tool, in: scope)
            }
        } failures: { limit in
            ForEach(Array(group.tools.lazy.filter { $0.status == .failed }.prefix(limit))) { tool in
                toolRow(tool, in: scope)
            }
        }
        #if os(iOS)
        .background {
            if let geometryProbe, geometryProbe.id == group.id {
                ChatActivityGeometryMarker(capture: geometryProbe.capture)
            }
        }
        #endif
    }

    private func toolRow(_ tool: ChatTool, in scope: ChatActivityInspection.Scope) -> some View {
        ChatToolRow(tool: tool, inspection: inspection, groupScope: scope, onInspect: onInspect) { isFocused in
            inspection.focusTool(tool.id, in: scope, isFocused: isFocused)
        }
    }

    private func groupSymbol(_ tally: ChatActivityTally) -> String {
        if tally.running > 0 { return "circle.dashed" }
        if tally.failed > 0 { return "exclamationmark.circle" }
        return tally.total > 0 && tally.succeeded == tally.total ? "checkmark.circle" : "circle"
    }
}

/// Keep the native disclosure and the failure button as separate controls.
/// The detail below spans the full width of both controls.
private struct ChatActivityPanel<Detail: View, Failures: View>: View {
    let scope: ChatActivityInspection.Scope
    let inspection: ChatActivityInspection
    let tally: ChatActivityTally
    let detailCount: Int
    let paged: Bool
    var title: String?
    var status: String?
    var toolID: String?
    let symbol: String
    var readingHeaderRowID: String?
    var offersFailureFilter = true
    var firstFailedCall: () -> String? = { nil }
    let onInspect: () -> Void
    @ViewBuilder let detail: (Int) -> Detail
    @ViewBuilder let failures: (Int) -> Failures

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatColors) private var colors
    @AccessibilityFocusState private var focusedControl: Control?
    @FocusState private var keyboardControl: Control?

    private enum Control: Hashable { case disclosure, failures, all }

    var body: some View {
        let choice = inspection.choice(in: scope)
        let filtering = choice?.mode == .failures
        let separateFailure = (offersFailureFilter && tally.failed > 0) || filtering
        let headerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                DisclosureGroup(isExpanded: Binding(
                    get: { inspection.choice(in: scope) != nil },
                    set: { expanded in
                        if expanded {
                            onInspect()
                            inspection.open(scope, mode: .all)
                        } else {
                            inspection.close(scope)
                        }
                    }
                )) {
                    EmptyView()
                } label: {
                    Label {
                        Text(header(includesFailures: !separateFailure, separator: " · "))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: symbol).accessibilityHidden(true)
                    }
                    .accessibilityLabel(header(includesFailures: true, separator: ", "))
                }
                .modifier(ChatRowActionPresenter(
                    target: toolID.map { .tool(id: $0) },
                    showsToolDetails: choice != nil,
                    toggleDetails: {
                        if inspection.choice(in: scope) == nil {
                            onInspect()
                            inspection.open(scope, mode: .all, focusing: toolID)
                        } else {
                            inspection.close(scope)
                        }
                    },
                    contextMenu: true
                ))
                .tint(.secondary)
                .accessibilityIdentifier("conversation.activity.disclosure")
                .accessibilityFocused($focusedControl, equals: .disclosure)
                .focused($keyboardControl, equals: .disclosure)

                if separateFailure {
                    Button {
                        onInspect()
                        inspection.open(scope, mode: .failures, focusing: firstFailedCall())
                    } label: {
                        Text("\(tally.failed) failed")
                            .foregroundStyle(tally.failed == 0 ? Color.secondary : colors.failure)
                            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tally.failed == 1
                        ? "Show 1 failed operation" : "Show \(tally.failed) failed operations")
                    .accessibilityIdentifier("conversation.activity.failures")
                    .accessibilityFocused($focusedControl, equals: .failures)
                    .focused($keyboardControl, equals: .failures)
                }
            }
            .chatReadingMarker(rowID: readingHeaderRowID, .header)

            if let choice {
                if filtering {
                    let operations = tally.total == 1 ? "operation" : "operations"
                    Button("All \(tally.total)") { inspection.open(scope, mode: .all) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Show all \(tally.total) \(paged ? "loaded " : "")\(operations)")
                        .accessibilityIdentifier("conversation.activity.all")
                        .accessibilityFocused($focusedControl, equals: .all)
                        .focused($keyboardControl, equals: .all)
                    if tally.failed == 0 {
                        Text("No failed operations")
                    } else {
                        failures(choice.visibleLimit)
                    }
                } else {
                    detail(choice.visibleLimit)
                }
                if (filtering ? tally.failed : detailCount) > choice.visibleLimit {
                    Button("Show more") { inspection.showMore(in: scope) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("conversation.activity.more")
                }
            }
        }
        .chatFont(.caption)
        .foregroundStyle(.secondary)
        .transaction { if reduceMotion { $0.animation = nil } }
        .onChange(of: choice?.anchor) { _, new in
            if focusedControl != nil || keyboardControl != nil { inspection.focus(new, isFocused: true) }
        }
        .onChange(of: focusedControl != nil || keyboardControl != nil) { _, isFocused in
            inspection.focus(choice?.anchor, isFocused: isFocused)
        }
    }

    private func header(includesFailures: Bool, separator: String) -> String {
        if let title, let status, !offersFailureFilter {
            return [title, status].joined(separator: separator)
        }
        let labels = tally.labels(loaded: paged, includesFailures: includesFailures)
        let parts = [title, status].compactMap { $0 } + labels
        return parts.isEmpty ? "Operations" : parts.joined(separator: separator)
    }
}

private struct ChatToolRow: View {
    let tool: ChatTool
    let inspection: ChatActivityInspection
    var groupScope: ChatActivityInspection.Scope?
    var agentPath: [String] = []
    let onInspect: () -> Void
    var onFocus: (Bool) -> Void = { _ in }
    @Environment(\.chatReadingRowID) private var readingRowID
    @AccessibilityFocusState private var statusFocused: Bool

    var body: some View {
        let descriptor = tool.descriptor
        let scope = groupScope ?? .tool(tool.id)
        let showsDetails = inspection.choice(in: scope) != nil
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: toolSymbol(tool.status))
                .accessibilityHidden(true)
            Image(systemName: descriptor.symbolName)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if !agentPath.isEmpty {
                    Text(agentPath.joined(separator: " › ")).chatFont(.caption2)
                }
                Text("\(descriptor.title) · \(tool.status.displayLabel)")
                    .chatFont(.caption, .medium)
                    .modifier(ChatRowActionPresenter(
                        target: .tool(id: tool.id), showsToolDetails: showsDetails,
                        toggleDetails: {
                            if inspection.choice(in: scope) == nil {
                                onInspect()
                                inspection.open(scope, mode: .all, focusing: tool.id)
                            } else {
                                inspection.close(scope)
                            }
                        },
                        contextMenu: true
                    ))
                    .accessibilityFocused($statusFocused)
                    .onChange(of: statusFocused) { _, isFocused in onFocus(isFocused) }
                if groupScope == nil, showsDetails {
                    Text(tool.name)
                        .chatFont(.caption2, role: .monospace)
                        .textSelection(.enabled)
                }
                if let provider = descriptor.provider {
                    Text(provider).chatFont(.caption2).foregroundStyle(.secondary)
                }
                if !tool.summary.isEmpty {
                    Text(tool.summary)
                        .chatFont(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .chatReadingMarker(rowID: readingRowID, .member(tool.id))
    }
}

private func toolSymbol(_ status: ChatToolStatus) -> String {
    switch status {
    case .running: "circle.dashed"
    case .succeeded: "checkmark.circle"
    case .failed: "xmark.circle"
    case .other: "circle"
    }
}

/// A subagent, plan, task list, reasoning summary, notice or file change, and
/// whatever a subagent did inside its own card.
struct ChatAgentEventRow: View {
    let event: ChatAgentEvent
    let inspection: ChatActivityInspection
    let paged: Bool
    let onInspect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch event.content {
            case .subagent(let subagent):
                ChatActivityPanel(
                    scope: .agent(event.id), inspection: inspection,
                    tally: ChatActivityTally(events: event.children), detailCount: event.children.count, paged: paged,
                    title: subagent.displayName, status: subagent.progress.label, symbol: "person.2",
                    onInspect: onInspect
                ) { limit in
                    if !subagent.summary.isEmpty { Text(subagent.summary).textSelection(.enabled) }
                    ForEach(event.children.prefix(limit)) { child in
                        ChatAgentEventRow(event: child, inspection: inspection, paged: paged, onInspect: onInspect)
                    }
                } failures: { limit in
                    ForEach(ChatActivityTally.failures(in: event.children).prefix(limit)) { failure in
                        ChatToolRow(tool: failure.tool, inspection: inspection, agentPath: failure.agentPath, onInspect: onInspect)
                    }
                }
            case .checklist(let checklist):
                checklistView(checklist)
            case .reasoning(let summary):
                DisclosureGroup("Reasoning summary") {
                    Text(summary).textSelection(.enabled)
                }
            case .notice(let notice):
                Label(notice.text, systemImage: Self.symbol(notice.kind))
                    .accessibilityLabel("\(notice.label). \(notice.text)")
            case .fileChange(let change):
                Label(change.path, systemImage: "doc.badge.ellipsis").chatFont(.caption, role: .monospace)
                if let summary = change.summary { Text(summary) }
                if let diff = change.diff { ChatDiffDisclosure(diff: diff) }
            case .message(let message):
                ChatMarkdownView(text: message.text, style: .footnote)
            case .tool(let tool):
                ChatToolRow(tool: tool, inspection: inspection, onInspect: onInspect)
            case .request(let request):
                Label(request.prompt, systemImage: "questionmark.bubble")
                Text(request.outcome)
                    .foregroundStyle(.secondary)
            case .placeholder(let text):
                ChatPlaceholderRow(text: text)
            }
        }
        .chatFont(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func checklistView(_ checklist: ChatChecklist) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(checklist.title).chatFont(.caption, .semibold)
            ForEach(checklist.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.symbol(step.progress.state))
                    Text(step.title)
                    Spacer(minLength: 4)
                    Text(step.progress.label).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private static func symbol(_ state: ChatProgress.State) -> String {
        switch state {
        case .waiting: "circle"
        case .running: "clock"
        case .succeeded: "checkmark.circle"
        case .failed: "xmark.circle"
        }
    }

    private static func symbol(_ kind: ChatAgentNotice.Kind) -> String {
        switch kind {
        case .information: "info.circle"
        case .problem: "exclamationmark.circle"
        case .modelChange: "arrow.triangle.2.circlepath"
        case .compaction: "arrow.down.right.and.arrow.up.left"
        }
    }
}

#if os(iOS)
// The Gallery converts this marker's actual UIKit bounds to the window.
// The probe adds no geometry preferences or scrolling feedback.
private struct ChatActivityGeometryProbe {
    let id: String
    let capture: (UIView) -> Void
}

private struct ChatActivityGeometryProbeKey: EnvironmentKey {
    static let defaultValue: ChatActivityGeometryProbe? = nil
}

private extension EnvironmentValues {
    var chatActivityGeometryProbe: ChatActivityGeometryProbe? {
        get { self[ChatActivityGeometryProbeKey.self] }
        set { self[ChatActivityGeometryProbeKey.self] = newValue }
    }
}

@_spi(ChatReplay) public extension View {
    func chatReplayActivityGeometry(id: String, capture: @escaping (UIView) -> Void) -> some View {
        environment(\.chatActivityGeometryProbe, ChatActivityGeometryProbe(id: id, capture: capture))
    }
}

private struct ChatActivityGeometryMarker: UIViewRepresentable {
    let capture: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let marker = UIView()
        marker.isUserInteractionEnabled = false
        capture(marker)
        return marker
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
