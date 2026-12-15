import ChatCore
import SwiftUI

/// A person's message is a compact trailing bubble; the agent's is document
/// content across the full width. A user-role message that is harness markup
/// is drawn as a card: trailing when the person caused it (a shell or slash
/// command), full width when the agent's machinery did.
struct ChatMessageRow: View, Equatable {
    let message: ChatMessage
    var replyCopyVisible: Bool?

    @Environment(\.chatColors) private var colors

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.replyCopyVisible == rhs.replyCopyVisible
    }

    var body: some View {
        content
            .environment(\.chatActionTarget, message.envelope == nil ? .message(id: message.id) : nil)
    }

    @ViewBuilder
    private var content: some View {
        switch message.role {
        case .user:
            if let envelope = message.envelope {
                envelopeRow(envelope)
            } else {
                bubble
            }
        case .assistant:
            // Only the agent's own replies can be quoted.
            VStack(alignment: .leading, spacing: 4) {
                ChatMarkdownView(text: message.text)
                    .environment(\.chatQuoteSourceID, message.id)
                if let replyCopyVisible {
                    ChatReplyCopyButton(message: message, isVisible: replyCopyVisible)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .other:
            ChatMarkdownView(text: message.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func envelopeRow(_ envelope: ChatEnvelope) -> some View {
        switch envelope.origin {
        case .person:
            VStack(alignment: .trailing, spacing: 3) {
                ChatEnvelopeCard(envelope: envelope)
                deliveryCaption
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, ChatMetrics.bubbleInset)
        case .agent:
            ChatEnvelopeCard(envelope: envelope)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var deliveryCaption: some View {
        if let delivery = message.delivery {
            Text(delivery.caption)
                .chatFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 3) {
            ChatSelectableText(AttributedString(message.text), isPrompt: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(colors.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            deliveryCaption
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, ChatMetrics.bubbleInset)
    }
}

enum ChatMetrics {
    /// A readable column on iPad; a no-op at iPhone widths.
    static let maxColumnWidth: CGFloat = 760
    /// How far a trailing bubble stays from the leading edge.
    static let bubbleInset: CGFloat = 38
}

/// Long text starts folded, so one row does not push the rest off screen.
enum ChatFold {
    /// The beginning of the text, or nil when it is short enough to show.
    static func head(of text: String, lines: Int, characters: Int) -> String? {
        let split = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard split.count > lines || text.count > characters else { return nil }
        return String(split.prefix(lines).joined(separator: "\n").prefix(characters)) + "…"
    }
}

/// What the conversation is about, when it began somewhere else. It sits
/// where the person's first message would, without the accent: nobody sent it
/// from here.
struct ChatOpeningContextRow: View, Equatable {
    let context: ChatOpeningContext

    @State private var isExpanded = false

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.context == rhs.context }

    var body: some View {
        let head = ChatFold.head(of: context.text, lines: 12, characters: 960)
        VStack(alignment: .leading, spacing: 4) {
            if !context.label.isEmpty {
                Text(context.label)
                    .chatFont(.caption2, .medium)
                    .foregroundStyle(.secondary)
            }
            ChatSelectableText(AttributedString(isExpanded ? context.text : head ?? context.text))
            if head != nil {
                Button(isExpanded ? "Show less" : "Show more") { isExpanded.toggle() }
                    .chatFont(.caption)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, ChatMetrics.bubbleInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.openingContext")
    }
}

/// What a harness envelope says, as a card: what kind of event, its subject
/// and state, a sentence on what happened, the content it carried, and its
/// identifiers behind a disclosure.
struct ChatEnvelopeCard: View {
    let envelope: ChatEnvelope

    @State private var showsBody = false
    @State private var showsDetails = false
    @Environment(\.chatColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let headline = envelope.headline {
                ChatSelectableText(
                    AttributedString(headline),
                    style: .init(font: .init(style: .subheadline), tone: envelope.tone == .failure ? .failure : .primary)
                )
            }
            if let content = envelope.body {
                contentView(content)
            }
            if !envelope.details.isEmpty {
                DisclosureGroup(isExpanded: $showsDetails) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(envelope.details) { detail in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(detail.label)
                                    .chatFont(.caption2, .semibold)
                                    .foregroundStyle(.secondary)
                                Text(detail.value)
                                    .chatFont(.caption, role: .monospace)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                } label: {
                    Text("Details")
                        .chatFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .tint(.secondary)
            }
        }
        .padding(12)
        .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.envelope.\(envelope.tag)")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: envelope.symbolName)
                .font(.body)
                .foregroundStyle(accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(envelope.eyebrow.uppercased())
                    .chatFont(.caption2, .semibold)
                    .foregroundStyle(.secondary)
                Text(envelope.title)
                    .chatFont(.callout, isCommand ? .medium : .semibold, role: isCommand ? .monospace : .body)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if let status = envelope.status {
                Text(status)
                    .chatFont(.caption2, .semibold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(accent)
                    .background(accent.opacity(0.14), in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func contentView(_ content: String) -> some View {
        let head = ChatFold.head(of: content, lines: 6, characters: 480)
        let shown = showsBody ? content : head ?? content
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if envelope.bodyIsCode {
                    ChatSelectableText(
                        AttributedString(shown),
                        style: .init(font: .init(style: .caption, role: .monospace))
                    )
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    ChatMarkdownView(text: shown, style: .subheadline)
                }
            }
            if head != nil {
                Button(showsBody ? "Show less" : "Show more") { showsBody.toggle() }
                    .chatFont(.caption)
                    .buttonStyle(.borderless)
            }
        }
    }

    private var isCommand: Bool {
        envelope.kind == .shellCommand || envelope.kind == .slashCommand
    }

    private var accent: Color {
        switch envelope.tone {
        case .neutral: colors.secondaryText ?? .secondary
        case .running: colors.running
        case .success: colors.success
        case .failure: colors.failure
        case .attention: colors.attention
        }
    }

    private var background: Color {
        switch envelope.origin {
        case .person: colors.accent.opacity(0.10)
        case .agent: Color.secondary.opacity(0.08)
        }
    }
}

/// Content this build cannot present, in the host app's words.
struct ChatPlaceholderRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.square.dashed")
            Text(text)
            Spacer(minLength: 0)
        }
        .chatFont(.caption)
        .foregroundStyle(.secondary)
    }
}
