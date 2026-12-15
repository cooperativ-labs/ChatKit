import ChatCore
import SwiftUI

/// Connection trouble, or content that could not be placed, pinned above the
/// transcript.
struct ChatBanners: View {
    let banners: [ChatNotice]
    let onIntent: (ChatIntent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(banners) { banner in
                HStack(spacing: 6) {
                    Image(systemName: banner.symbol)
                    Text([banner.title, banner.detail].compactMap { $0 }.joined(separator: " · ")).lineLimit(2)
                    Spacer(minLength: 0)
                    ChatNoticeActions(notice: banner, onIntent: onIntent)
                }
                .chatFont(.caption2)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.thinMaterial)
                .foregroundStyle(banner.isTrouble ? .primary : .secondary)
            }
        }
    }
}

/// Why the conversation can only be read, where the composer would be.
struct ChatReadOnlyNotice: View {
    let notice: ChatNotice
    let onIntent: (ChatIntent) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: notice.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).chatFont(.caption, .medium)
                if let detail = notice.detail { Text(detail) }
            }
            Spacer(minLength: 0)
            ChatNoticeActions(notice: notice, onIntent: onIntent)
        }
        .chatFont(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: ChatMetrics.maxColumnWidth)
        .frame(maxWidth: .infinity)
        .background(.thinMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.readOnly")
    }
}

struct ChatNoticeActions: View {
    let notice: ChatNotice
    let onIntent: (ChatIntent) -> Void

    var body: some View {
        ForEach(notice.actions.filter(\.control.isOffered)) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                onIntent(.hostAction(id: action.id))
            } label: {
                if let symbol = action.symbolName {
                    Label(action.title, systemImage: symbol)
                } else {
                    Text(action.title)
                }
            }
            .buttonStyle(.borderless)
            .disabled(!action.control.isEnabled)
            .accessibilityHint(action.control.disabledReason ?? action.hint ?? "")
        }
    }
}

extension ChatNotice {
    var isTrouble: Bool { kind == .connection || kind == .failure }

    var symbol: String {
        if let symbolName { return symbolName }
        return switch kind {
        case .agentState: "hourglass"
        case .connection: "wifi.slash"
        case .unavailable: "nosign"
        case .readOnly: "eye"
        case .information: "info.circle"
        case .failure: "exclamationmark.circle"
        }
    }
}

/// Sends that did not simply succeed. A refused send and an uncertain one
/// look different and offer different ways out: a refused message was not
/// delivered, so its text goes back to the composer; an uncertain one may
/// have arrived, so sending it again is labelled as a new message. Every way
/// out that sends creates a new message; nothing is replayed on its own.
struct ChatOperationRows: View {
    let operations: [ChatOperation]
    let onIntent: (ChatIntent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(operations) { operation in
                ChatOperationRow(operation: operation, onIntent: onIntent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
    }
}

private struct ChatOperationRow: View {
    let operation: ChatOperation
    let onIntent: (ChatIntent) -> Void

    @Environment(\.chatColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Label(operation.title, systemImage: symbol)
                    .chatFont(.caption, .semibold)
                    .foregroundStyle(tint)
                Text(operation.detail)
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
                if !operation.text.isEmpty {
                    Text(operation.text)
                        .chatFont(.callout)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            if !operation.actions.isEmpty {
                ChatButtonRow {
                    ForEach(operation.actions, id: \.self) { action in
                        button(for: action)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.operation.\(kindName)")
    }

    @ViewBuilder
    private func button(for action: ChatOperation.Action) -> some View {
        let button = Button(operation.label(for: action)) {
            if action == .copyText { ChatPasteboard.copy(operation.text) }
            onIntent(.resolveOperation(id: operation.id, action: action))
        }
        switch action {
        case .edit:
            button.buttonStyle(.borderedProminent)
                .accessibilityIdentifier("conversation.operation.edit")
        case .sendAgain:
            button.buttonStyle(.bordered)
                .accessibilityIdentifier("conversation.operation.sendAgain")
        case .checkAgain:
            button.buttonStyle(.bordered)
                .accessibilityIdentifier("conversation.operation.checkAgain")
        case .copyText:
            button.buttonStyle(.bordered)
                .accessibilityIdentifier("conversation.operation.copyText")
        case .dismiss:
            button.buttonStyle(.borderless)
                .accessibilityIdentifier("conversation.operation.dismiss")
        }
    }

    private var symbol: String {
        switch operation.kind {
        case .refused: "arrow.uturn.backward.circle"
        case .uncertain: "questionmark.circle"
        case .needsReview: "exclamationmark.circle"
        }
    }

    private var tint: Color {
        switch operation.kind {
        case .refused: colors.attention
        case .uncertain: colors.uncertain
        case .needsReview: colors.secondaryText ?? .secondary
        }
    }

    private var kindName: String {
        switch operation.kind {
        case .refused: "refused"
        case .uncertain: "uncertain"
        case .needsReview: "needsReview"
        }
    }
}

/// Buttons side by side, or one under the other when there is no room for
/// their labels. They stop growing where the composer's own buttons do: these
/// rows sit above the composer and must not push Send off the screen.
struct ChatButtonRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 8) { content }
        }
        // Inside the limit: a host's own font is made at the size it finds.
        .chatControlFont(.subheadline)
        .dynamicTypeSize(...FloatingControlMetrics.largestTypeSize)
    }
}
