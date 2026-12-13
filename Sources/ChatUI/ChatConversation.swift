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
///
/// With a quote binding and `ChatComposerState.quoting` turned on, selecting
/// part of an agent's reply offers "Ask about this", which stages the
/// selection above the field. A staged quote, like the draft, survives a
/// request and a running turn, and is dropped when `conversationID` changes
/// or the conversation becomes read-only.
public struct ChatConversation: View {
    private let snapshot: ChatSnapshot
    private let draft: Binding<String>
    private let quote: Binding<ChatQuote?>?
    private let recordingLevel: (() -> Double)?
    private let onFiles: ([ChatPastedFile]) -> Void
    private let onIntent: (ChatIntent) -> Void

    /// Kept here, not in the request's controls, so it survives them.
    @State private var answers = ChatAnswerDrafts()
    @State private var composerFocused = false
    /// The keyboard is raised on arrival or not at all, decided once per
    /// conversation, when enough is known.
    @State private var consideredFocus = false
    @State private var quoteRouter = ChatQuoteRouter()
    @Environment(\.chatColors) private var colors

    /// - Parameters:
    ///   - draft: The host app's text for the next message. The host app
    ///     clears it when it takes a message.
    ///   - recordingLevel: The microphone level while listening, 0...1. Read
    ///     only by the level meter, so an observable value that changes many
    ///     times a second redraws nothing else. Nil uses the snapshot's own.
    ///   - onFiles: Files pasted or dropped into the field, for the host app
    ///     to load and stage.
    public init(
        snapshot: ChatSnapshot,
        draft: Binding<String>,
        recordingLevel: (() -> Double)? = nil,
        onFiles: @escaping ([ChatPastedFile]) -> Void = { _ in },
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.init(
            snapshot: snapshot, draft: draft, quote: nil,
            recordingLevel: recordingLevel, onFiles: onFiles, onIntent: onIntent
        )
    }

    /// A conversation whose agent replies can be quoted into the next
    /// message, when `ChatComposerState.quoting` offers it.
    ///
    /// - Parameter quote: The host app's staged quote, kept apart from the
    ///   draft. ChatKit sets it when the person chooses "Ask about this",
    ///   removes it when they ask, and drops it when `conversationID` changes
    ///   or the conversation becomes read-only. The host app clears it with
    ///   the draft when it takes the message, and on any other loss of scope.
    public init(
        snapshot: ChatSnapshot,
        draft: Binding<String>,
        quote: Binding<ChatQuote?>,
        recordingLevel: (() -> Double)? = nil,
        onFiles: @escaping ([ChatPastedFile]) -> Void = { _ in },
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.init(
            snapshot: snapshot, draft: draft, quote: Optional(quote),
            recordingLevel: recordingLevel, onFiles: onFiles, onIntent: onIntent
        )
    }

    private init(
        snapshot: ChatSnapshot,
        draft: Binding<String>,
        quote: Binding<ChatQuote?>?,
        recordingLevel: (() -> Double)?,
        onFiles: @escaping ([ChatPastedFile]) -> Void,
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.snapshot = snapshot
        self.draft = draft
        self.quote = quote
        self.recordingLevel = recordingLevel
        self.onFiles = onFiles
        self.onIntent = onIntent
    }

    public var body: some View {
        let _ = updateQuoteRouter()
        ChatTranscript(snapshot: snapshot, onIntent: onIntent)
            .environment(\.chatQuoteTarget, quoteTarget)
            .safeAreaInset(edge: .top, spacing: 0) {
                ChatBanners(banners: snapshot.banners, onIntent: onIntent)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputSurface
            }
            .chatControlFont(.body)
            .onAppear(perform: considerFocus)
            .onChange(of: snapshot.phase) { _, _ in considerFocus() }
            .onChange(of: snapshot.conversationID) { _, _ in
                quote?.wrappedValue = nil
                answers = ChatAnswerDrafts()
                composerFocused = false
                consideredFocus = false
                considerFocus()
            }
            // The composer comes back without the keyboard it had before.
            .onChange(of: snapshot.pendingRequest != nil) { _, pending in
                if pending { composerFocused = false }
            }
            .onChange(of: isReadOnly) { _, readOnly in
                if readOnly { quote?.wrappedValue = nil }
            }
    }

    private var isReadOnly: Bool {
        if case .readOnly = snapshot.input { return true }
        return false
    }

    private var quoting: ChatQuoting? {
        guard quote != nil, case .composer(let composer) = snapshot.input else { return nil }
        return composer.quoting
    }

    /// Offered only while the composer itself is shown: a pending request
    /// takes its place, and a stale menu cannot stage behind it.
    private var quoteTarget: ChatQuoteTarget? {
        guard let quoting, quoting.control.isOffered else { return nil }
        let composerIsShown = if case .composer = snapshot.footer { true } else { false }
        return ChatQuoteTarget(
            router: quoteRouter, conversationID: snapshot.conversationID, isOffered: composerIsShown
        )
    }

    private func updateQuoteRouter() {
        let composerIsShown = if case .composer = snapshot.footer { true } else { false }
        let conversationID = snapshot.conversationID
        let quote = quote
        quoteRouter.update(
            conversationID: conversationID,
            quoting: quoting ?? ChatQuoting(),
            composerIsShown: composerIsShown && quote != nil
        ) { [$composerFocused] staged in
            guard staged.conversationID == conversationID else { return }
            quote?.wrappedValue = staged
            $composerFocused.wrappedValue = true
        }
    }

    /// The host's quote, as long as it belongs to this conversation.
    private var scopedQuote: Binding<ChatQuote?>? {
        guard let quote else { return nil }
        let conversationID = snapshot.conversationID
        return Binding(
            get: { quote.wrappedValue.flatMap { $0.conversationID == conversationID ? $0 : nil } },
            set: { quote.wrappedValue = $0 }
        )
    }

    /// Raises the keyboard only when the next move is the person's; a
    /// conversation still loading waits until it has loaded.
    private func considerFocus() {
        guard !consideredFocus, snapshot.phase != .connecting else { return }
        consideredFocus = true
        if snapshot.shouldFocusOnOpen { composerFocused = true }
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
            ChatComposer(
                state: state,
                turn: snapshot.turnControls,
                draft: draft,
                quote: scopedQuote,
                focus: $composerFocused,
                recordingLevel: recordingLevel,
                onFiles: onFiles,
                onIntent: onIntent
            )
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
