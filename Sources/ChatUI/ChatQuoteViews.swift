import ChatCore
import SwiftUI

/// Carries "Ask about this" from a selection in the transcript to the
/// composer of the conversation that drew it.
///
/// `ChatConversation` keeps one and refreshes it on every update, so a menu
/// built before a change and tapped after it reads the conversation as it is
/// now, not as it was.
@MainActor
final class ChatQuoteRouter {
    private(set) var conversationID = ""
    private(set) var quoting = ChatQuoting()
    /// The composer is on screen: no request in its place, not read-only.
    private(set) var composerIsShown = false
    private var stage: (ChatQuote) -> Void = { _ in }

    func update(
        conversationID: String, quoting: ChatQuoting, composerIsShown: Bool, stage: @escaping (ChatQuote) -> Void
    ) {
        self.conversationID = conversationID
        self.quoting = quoting
        self.composerIsShown = composerIsShown
        self.stage = stage
    }

    /// Whether a selection in `conversationID` may offer the action at all.
    func offers(in conversationID: String) -> Bool {
        composerIsShown && quoting.control.isOffered && conversationID == self.conversationID
    }

    /// Stages the quote if nothing changed since it was offered. Returns
    /// whether it did.
    @discardableResult
    func stageIfCurrent(_ quote: ChatQuote) -> Bool {
        guard offers(in: quote.conversationID), quoting.stagingProblem(quote.text) == nil else { return false }
        stage(quote)
        return true
    }
}

/// What a selectable text view needs to offer a quote: who to hand it to,
/// and whether that is possible in this conversation right now.
struct ChatQuoteTarget: Equatable {
    let router: ChatQuoteRouter
    let conversationID: String
    let isOffered: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.router === rhs.router && lhs.conversationID == rhs.conversationID && lhs.isOffered == rhs.isOffered
    }
}

private struct ChatQuoteTargetKey: EnvironmentKey {
    static var defaultValue: ChatQuoteTarget? { nil }
}

/// The reply a quote would come from. Set only around an agent's reply, so
/// nothing else in the transcript can be quoted.
private struct ChatQuoteSourceKey: EnvironmentKey {
    static var defaultValue: String? { nil }
}

extension EnvironmentValues {
    var chatQuoteTarget: ChatQuoteTarget? {
        get { self[ChatQuoteTargetKey.self] }
        set { self[ChatQuoteTargetKey.self] = newValue }
    }

    var chatQuoteSourceID: String? {
        get { self[ChatQuoteSourceKey.self] }
        set { self[ChatQuoteSourceKey.self] = newValue }
    }
}

/// The staged quote, above the field: read-only, in the code face, folded
/// to a few lines with a way to read it all, and removable on its own.
struct ChatQuotePreview: View {
    let quote: ChatQuote
    let onRemove: () -> Void

    @State private var isExpanded = false
    @Environment(\.chatColors) private var colors

    private static let foldedLines = 4

    private var isLong: Bool {
        quote.text.split(separator: "\n", omittingEmptySubsequences: false).count > Self.foldedLines
            || quote.text.count > 240
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Label("Quoted excerpt", systemImage: "text.quote")
                    .chatFont(.caption2, .medium)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if isLong {
                    Button(isExpanded ? "Show less" : "Show all") { isExpanded.toggle() }
                        .chatFont(.caption2)
                        .buttonStyle(.borderless)
                        .frame(minHeight: 32)
                        .accessibilityIdentifier("conversation.composer.quote.expand")
                }
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove quote")
                .accessibilityHint("Your question stays.")
                .accessibilityIdentifier("conversation.composer.quote.remove")
            }
            excerpt
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.bottom, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10, style: .continuous)
                .fill(colors.accent.opacity(0.6))
                .frame(width: 3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.composer.quote")
    }

    @ViewBuilder
    private var excerpt: some View {
        let text = Text(quote.text)
            .chatFont(.footnote, role: .monospace)
            .foregroundStyle(colors.text ?? .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Quoted excerpt")
            .accessibilityValue(quote.text)
            .accessibilityIdentifier("conversation.composer.quote.text")
        if isExpanded {
            ScrollView { text }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            text
                .lineLimit(Self.foldedLines)
                .truncationMode(.tail)
        }
    }
}
