import ChatCore
import SwiftUI

/// Messages waiting for the agent to be ready, under a header that says how
/// many there are and folds them away. Each can be sent into the running turn,
/// pulled back into the composer, or deleted; the rest go out by themselves,
/// oldest first.
///
/// A draft steered into the turn and not yet confirmed shows as a status line
/// apart from the list, and is not counted in it.
///
/// Folding and unfolding changes only this view: nothing is sent to the host.
struct ChatWaitingRows: View {
    /// In the host app's order, with controls already held where the screen's
    /// state rules them out.
    let messages: [ChatWaitingMessage]
    let pendingSteers: [ChatPendingSteer]
    /// The running turn, which steering needs.
    let turnID: String?
    @Binding var isCollapsed: Bool
    /// The list scrolls past this height, so a long queue leaves room to read.
    let heightLimit: CGFloat
    /// Off when large text and the keyboard leave no room for the list: only
    /// the header shows, so the composer's buttons stay on screen.
    let hasRoom: Bool
    /// Puts the keyboard away.
    let makeRoom: () -> Void
    @State private var listHeight: CGFloat = 0
    @Environment(\.chatColors) private var colors
    @Environment(\.chatActionContext) private var actions

    private var summary: ChatWaitingSummary {
        ChatWaitingSummary(waiting: messages, pendingSteers: pendingSteers)
    }

    private var isFolded: Bool { isCollapsed || !hasRoom }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if summary.count > 0 {
                header
            }
            ForEach(pendingSteers) { steer in
                Label(steer.status.label, systemImage: "arrow.turn.down.right")
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("conversation.queued.pendingSteer")
            }
            if summary.count > 0, !isFolded {
                list
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Large, but not so large that the composer is pushed off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.queued")
    }

    // MARK: - Header

    private var title: String {
        [summary.countLabel, summary.location?.label].compactMap { $0 }.joined(separator: " · ")
    }

    /// The next message, while the list that would show it is folded away.
    private var preview: String? {
        guard isFolded, hasRoom, let next = summary.next else { return nil }
        return "Next up · " + next.text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Changes under way, while the rows that would show them are folded away.
    private var changes: String? {
        guard isFolded else { return nil }
        let labels = messages.compactMap(\.activity.label)
        return labels.isEmpty ? nil : Set(labels).sorted().joined(separator: " ")
    }

    private var header: some View {
        Button { toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).chatFont(.caption, .semibold)
                    if let preview {
                        Text(preview).lineLimit(1)
                    }
                    if let changes {
                        Text(changes)
                    }
                    if let problem = summary.problemLabel {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .foregroundStyle(colors.attention)
                    }
                }
                Spacer(minLength: 0)
            }
            .chatFont(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...FloatingControlMetrics.largestTypeSize)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityLabel([title, preview, changes, summary.problemLabel].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(isFolded ? "Collapsed" : "Expanded")
        .accessibilityHint(isFolded ? "Shows the waiting messages." : "Hides the waiting messages.")
        .accessibilityAction { toggle() }
        .accessibilityIdentifier("conversation.queued.header")
    }

    /// Without room, opening the list means putting the keyboard away.
    private func toggle() {
        if hasRoom {
            isCollapsed.toggle()
        } else {
            isCollapsed = false
            makeRoom()
        }
    }

    // MARK: - Rows

    /// Always a scroll view, so a row keeps its identity, and VoiceOver its
    /// place, as the queue grows past the limit and back.
    private var list: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(messages) { message in
                    row(message, position: (messages.firstIndex { $0.id == message.id } ?? 0) + 1)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        }
        // Keep the composer in place while someone scrolls to a row action.
        .scrollDismissesKeyboard(.never)
        .scrollBounceBehavior(.basedOnSize)
        // Nothing to scroll while the rows fit.
        .scrollDisabled(listHeight <= heightLimit)
        .frame(height: min(max(listHeight, 44), heightLimit))
    }

    private func row(_ message: ChatWaitingMessage, position: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(position)")
                    .chatFont(.caption, .semibold)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(message.text)
                    .chatFont(.callout)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Queued message \(position) of \(messages.count): \(message.text)")
                    .modifier(ChatRowActionPresenter(target: .waiting(id: message.id)))
            }
            if let state = state(of: message) {
                Text(state)
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("conversation.queued.state")
            }
            if let failure = message.failure {
                Text(failure)
                    .chatFont(.caption)
                    .foregroundStyle(colors.attention)
                    .accessibilityIdentifier("conversation.queued.failure")
            }
            if message.steer.isOffered || message.edit.isOffered || message.remove.isOffered {
                controls(message)
            }
            ForEach(reasons(of: message), id: \.self) { reason in
                Text(reason)
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("conversation.queued.reason")
            }
        }
        .padding(10)
        .modifier(ChatRowActionPresenter(target: .waiting(id: message.id), contextMenu: true, accessibility: false))
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.queued.message")
    }

    /// Where it waits, when the header cannot say it for every row, and what
    /// is being done to it.
    private func state(of message: ChatWaitingMessage) -> String? {
        let location = summary.location == nil ? message.location.label : nil
        let parts = [location, message.activity.label].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Why this row's controls are off, each reason once. A change under way
    /// is already said by the row's state.
    private func reasons(of message: ChatWaitingMessage) -> [String] {
        guard message.activity == .waiting else { return [] }
        var reasons: [String] = []
        for control in [message.steer, message.edit, message.remove] {
            if let reason = control.disabledReason, !reasons.contains(reason) { reasons.append(reason) }
        }
        return reasons
    }

    private func controls(_ message: ChatWaitingMessage) -> some View {
        ChatButtonRow {
            if message.steer.isOffered, turnID != nil {
                Button { perform(.steer, for: message.id) } label: {
                    label("Steer", systemImage: "arrow.turn.down.right")
                }
                .tint(colors.accent)
                .disabled(!message.steer.isEnabled)
                .accessibilityHint(message.steer.disabledReason ?? "Sends this message into the current turn.")
                .accessibilityIdentifier("conversation.queued.steer")
            }
            if message.edit.isOffered {
                Button { perform(.edit, for: message.id) } label: {
                    label("Edit", systemImage: "pencil")
                }
                .disabled(!message.edit.isEnabled)
                .accessibilityHint(message.edit.disabledReason ?? "Moves this message back into the composer.")
                .accessibilityIdentifier("conversation.queued.edit")
            }
            if message.remove.isOffered {
                Button(role: .destructive) { perform(.remove, for: message.id) } label: {
                    label("Delete", systemImage: "trash")
                }
                .disabled(!message.remove.isEnabled)
                .accessibilityHint(message.remove.disabledReason ?? "Removes this message without sending it.")
                .accessibilityIdentifier("conversation.queued.remove")
            }
        }
        .buttonStyle(.bordered)
    }

    private func perform(_ kind: ChatAction.Kind, for messageID: String) {
        guard let actions else { return }
        actions.router.perform(kind, on: .waiting(id: messageID), scope: actions.scope)
    }

    /// Tall enough that the bordered button is a 44pt target.
    private func label(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage).frame(minHeight: 30)
    }
}
