import ChatCore
import SwiftUI

/// The conversation itself: transcript, delivery outcomes, and one input
/// surface, with connection status pinned above.
///
/// The input surface floats over the bottom of the transcript as a safe-area
/// inset rather than taking a slot beneath it, so the transcript scrolls
/// under it and its newest row always settles just above the field.
///
/// While the host waits on a request, its controls replace the composer: the
/// request is the one thing to answer, and it appears in full only there. The
/// draft belongs to the host app and is never touched here, so it comes back
/// with the composer, however the request was settled.
public struct ChatConversation<Composer: View>: View {
    private let snapshot: ChatSnapshot
    private let onIntent: (ChatIntent) -> Void
    private let composer: (ChatComposerState) -> Composer

    /// Kept here, not in the request's controls, so it survives them.
    @State private var answers = ChatAnswerDrafts()
    @Environment(\.chatColors) private var colors

    /// - Parameter composer: What to write with. It is drawn only while the
    ///   snapshot's footer is the composer.
    public init(
        snapshot: ChatSnapshot,
        onIntent: @escaping (ChatIntent) -> Void,
        @ViewBuilder composer: @escaping (ChatComposerState) -> Composer
    ) {
        self.snapshot = snapshot
        self.onIntent = onIntent
        self.composer = composer
    }

    public var body: some View {
        ChatTranscript(snapshot: snapshot, onIntent: onIntent)
            .safeAreaInset(edge: .top, spacing: 0) {
                ChatBanners(banners: snapshot.banners, onIntent: onIntent)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputSurface
            }
            .chatControlFont(.body)
            .onChange(of: snapshot.conversationID) { _, _ in answers = ChatAnswerDrafts() }
    }

    private var inputSurface: some View {
        VStack(spacing: 0) {
            if snapshot.backgroundTaskCount > 0 {
                let count = snapshot.backgroundTaskCount
                Label(count == 1 ? "1 background task running" : "\(count) background tasks running", systemImage: "square.stack")
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
            if let facts = snapshot.sessionFacts {
                Text(facts)
                    .chatFont(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
                    .chatColumn()
                    .accessibilityIdentifier("conversation.sessionFacts")
            }
            // With a request pending the composer is replaced by its choices,
            // so the stop control keeps its own row there. Otherwise it lives
            // in the composer, in place of the send button.
            if case .request = snapshot.footer {
                stopRow
            }
            if !snapshot.operations.isEmpty {
                ChatOperationRows(operations: snapshot.operations, onIntent: onIntent)
            }
            if !snapshot.waiting.isEmpty {
                ChatWaitingRows(messages: snapshot.waiting, turnID: snapshot.turnControls.turnID, onIntent: onIntent)
                    .chatColumn()
            }
            footer
        }
    }

    @ViewBuilder
    private var stopRow: some View {
        let turn = snapshot.turnControls
        if turn.cancel.isOffered || turn.cancelStatus != nil {
            HStack {
                if let status = turn.cancelStatus { Text(status).chatFont(.caption).foregroundStyle(.secondary) }
                Spacer()
                if turn.cancel.isOffered {
                    Button { onIntent(.cancelTurn(turnID: turn.turnID)) } label: { Label("Stop", systemImage: "stop.fill") }
                        .frame(minHeight: 44)
                        .disabled(!turn.cancel.isEnabled)
                        .accessibilityLabel("Stop current turn")
                        .accessibilityHint(turn.cancel.disabledReason ?? "")
                        .accessibilityIdentifier("conversation.stopTurn")
                }
            }
            .padding(.horizontal, 20)
            .chatColumn()
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch snapshot.footer {
        case .request(let request):
            ChatRequestControls(
                request: request,
                draft: $answers[snapshot.conversationID, request.requestID],
                onIntent: onIntent
            )
            .id([snapshot.conversationID, request.requestID])
            .chatColumn()
        case .readOnly(let notice):
            ChatReadOnlyNotice(notice: notice, onIntent: onIntent)
        case .composer(let state):
            composer(state)
                // Matches the transcript's readable column on iPad; the fade
                // below still spans the full width.
                .chatColumn()
                // A soft fade rather than a bar: the field floats, and the
                // transcript passing beneath it stays out of the way.
                .background {
                    let background = colors.background ?? .chatSystemBackground
                    LinearGradient(
                        stops: [
                            .init(color: background.opacity(0), location: 0),
                            .init(color: background.opacity(0.92), location: 0.45),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
        }
    }
}

private extension View {
    func chatColumn() -> some View {
        frame(maxWidth: ChatMetrics.maxColumnWidth).frame(maxWidth: .infinity)
    }
}
