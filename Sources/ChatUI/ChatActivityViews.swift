import ChatCore
import SwiftUI

/// A run of tool calls as one line: the live call while running, a count once
/// settled. Settled runs start collapsed; expanding shows each call in order.
struct ChatActivityDisclosure: View, Equatable {
    let group: ChatActivityGroup

    @State private var isExpanded = false

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.group == rhs.group }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(group.tools) { tool in
                    ChatToolRow(tool: tool)
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                if group.isRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: group.failedCount > 0 ? "exclamationmark.circle" : "checkmark.circle")
                }
                Text(group.summary)
                    .lineLimit(1)
            }
            .chatFont(.caption)
            .foregroundStyle(.secondary)
        }
        .tint(.secondary)
        .accessibilityIdentifier("conversation.activity.disclosure")
    }
}

private struct ChatToolRow: View {
    let tool: ChatTool

    var body: some View {
        let descriptor = tool.descriptor
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .accessibilityLabel(statusLabel)
            Image(systemName: descriptor.symbolName)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(descriptor.title).chatFont(.caption, .medium)
                    if let provider = descriptor.provider {
                        Text(provider).chatFont(.caption2).foregroundStyle(.tertiary)
                    }
                }
                if !tool.summary.isEmpty {
                    Text(tool.summary)
                        .chatFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
    }

    private var symbol: String {
        switch tool.status {
        case .running: "circle.dashed"
        case .succeeded: "checkmark.circle"
        case .failed: "xmark.circle"
        case .other: "circle"
        }
    }

    private var statusLabel: String {
        switch tool.status {
        case .running: "Running"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .other(let value): value
        }
    }
}

/// A subagent, plan, task list, reasoning summary, notice or file change, and
/// whatever a subagent did inside its own card.
struct ChatAgentEventRow: View {
    let event: ChatAgentEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch event.content {
            case .subagent(let subagent):
                DisclosureGroup {
                    if !subagent.summary.isEmpty { Text(subagent.summary).textSelection(.enabled) }
                    ForEach(event.children) { child in
                        ChatAgentEventRow(event: child)
                    }
                } label: {
                    Label(subagent.name.isEmpty ? "Subagent" : subagent.name, systemImage: "person.2")
                    Text(subagent.progress.label).foregroundStyle(.secondary)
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
                Label(tool.summary.isEmpty ? tool.name : tool.summary, systemImage: Self.symbol(tool.status))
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

    private static func symbol(_ status: ChatToolStatus) -> String {
        switch status {
        case .running: "clock"
        case .succeeded: "checkmark.circle"
        case .failed: "xmark.circle"
        case .other: "circle"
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
