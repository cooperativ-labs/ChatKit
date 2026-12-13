import ChatCore
import SwiftUI

/// The scrolling transcript: the opening context, turns, history paging, and
/// tail following.
///
/// Whether to move the viewport is decided by `ChatTailFollowState`; this
/// view only reports events to it and applies the action it returns. That
/// depends on every row keeping its identifier while it streams.
public struct ChatTranscript: View {
    private let snapshot: ChatSnapshot
    private let onIntent: (ChatIntent) -> Void

    public init(snapshot: ChatSnapshot, onIntent: @escaping (ChatIntent) -> Void) {
        self.snapshot = snapshot
        self.onIntent = onIntent
    }

    public var body: some View {
        // Another conversation starts over: its own scroll position, nothing
        // expanded.
        ChatTranscriptContent(snapshot: snapshot, onIntent: onIntent)
            .id(snapshot.conversationID)
            .chatControlFont(.body)
    }
}

private struct ChatTranscriptContent: View {
    let snapshot: ChatSnapshot
    let onIntent: (ChatIntent) -> Void

    @State private var follow = ChatTailFollowState()
    @State private var viewportHeight: CGFloat = 0
    @State private var userIsDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var paging: ChatPaging { snapshot.paging }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let context = snapshot.openingContext {
                        ChatOpeningContextRow(context: context)
                            .equatable()
                            .id(context.id)
                    }
                    earlierControl
                    ForEach(snapshot.turns) { turn in
                        if let prompt = turn.prompt {
                            // Equatable rows let a tail update re-render only
                            // the row whose content changed.
                            ChatMessageRow(message: prompt)
                                .equatable()
                                .id(prompt.id)
                        }
                        ForEach(turn.entries) { entry in
                            ChatEntryRow(entry: entry)
                                .equatable()
                                .id(entry.id)
                        }
                    }
                    if snapshot.turns.isEmpty, snapshot.openingContext != nil {
                        // The context already fills the screen, so only a
                        // state with something to explain is said beneath it.
                        ChatEmptyTranscript(phase: snapshot.phase, showsMark: false)
                    }
                    if paging.hasNewer {
                        Button("Show newer messages") { onIntent(.loadNewer) }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                    }
                    Color.clear
                        .frame(height: 1)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: ChatTailPositionKey.self,
                                    value: geometry.frame(in: .named("conversation.transcript.scroll")).maxY
                                )
                            }
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                // A readable column on iPad; a no-op at iPhone widths. The
                // scroll view itself stays full width so edge drags still scroll.
                .frame(maxWidth: ChatMetrics.maxColumnWidth)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "conversation.transcript.scroll")
            // Dragging down through the keyboard pulls it away with the finger,
            // as in Messages; releasing above its top edge brings it back.
            .scrollDismissesKeyboard(.interactively)
            // Centred in what the floating chrome and composer leave visible,
            // not at the top of the scroll content.
            .overlay {
                if snapshot.turns.isEmpty, snapshot.openingContext == nil {
                    ChatEmptyTranscript(phase: snapshot.phase)
                        .frame(maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { viewportHeight = geometry.size.height }
                        .onChange(of: geometry.size.height) { old, height in
                            viewportHeight = height
                            // The keyboard, a queued message or a request took
                            // some of the space: the newest row moves up with
                            // it. The scroll view learns its new insets after
                            // this pass, so it is asked in the next one.
                            if height < old { Task { keepTailInView(proxy) } }
                        }
                }
            }
            .onPreferenceChange(ChatTailPositionKey.self) { bottom in
                guard let bottom, viewportHeight > 0 else { return }
                follow.viewportMoved(
                    distanceFromBottom: max(0, Double(bottom - viewportHeight)),
                    isUserDriven: userIsDragging
                )
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .onChanged { _ in userIsDragging = true }
                    .onEnded { _ in userIsDragging = false }
            )
            .accessibilityIdentifier("conversation.transcript")
            .onAppear {
                guard !paging.hasNewer, let row = tailRow else { return }
                proxy.scrollTo(row, anchor: .bottom)
            }
            .overlay(alignment: .bottomTrailing) {
                if follow.showsJumpToLatest, paging.tailID != nil {
                    Button {
                        apply(follow.jumpToLatest(reduceMotion: reduceMotion), proxy)
                        // Brings back the newest rows if they are not shown;
                        // following is on again, so they are scrolled to.
                        onIntent(.jumpToLatest)
                    } label: {
                        Label("Jump to latest", systemImage: "arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Jump to latest")
                    .accessibilityIdentifier("conversation.jumpToLatest")
                    .padding(16)
                }
            }
            .onChange(of: paging.prependAnchorID) { _, anchor in
                // Restoring the old first row after a history prepend keeps the
                // reader's viewport stable instead of jumping toward the past.
                apply(follow.historyPrepended(anchorID: anchor.flatMap(snapshot.rowID(containing:))), proxy)
            }
            .onChange(of: paging.tailID) { _, id in
                guard id != nil else { return }
                apply(follow.itemsAppended(tailIsRendered: !paging.hasNewer, reduceMotion: reduceMotion), proxy)
            }
            // A streamed reply grows under the identifier it already has.
            .onChange(of: snapshot.turns.last?.entries.last) { old, new in
                if old?.id == new?.id { keepTailInView(proxy) }
            }
        }
    }

    /// Scrolls to the newest row again after it, or the space for it, changed
    /// size. Nothing new arrived, so a reader elsewhere is told nothing, and a
    /// finger on the transcript is never pulled against.
    private func keepTailInView(_ proxy: ScrollViewProxy) {
        guard follow.isFollowing, !userIsDragging, !paging.hasNewer else { return }
        apply(.scrollToTail(animated: !reduceMotion), proxy)
    }

    private var tailRow: String? { paging.tailID.flatMap(snapshot.rowID(containing:)) }

    @ViewBuilder
    private var earlierControl: some View {
        switch paging.earlier {
        case .ready, .onHost:
            Button(paging.earlier == .ready ? "Show earlier messages" : "Load earlier messages") {
                onIntent(.loadOlder)
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
        case .limitReached:
            Text("History limit reached on this device")
                .chatFont(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        case .none:
            EmptyView()
        }
    }

    private func apply(_ action: ChatTailFollowState.Action, _ proxy: ScrollViewProxy) {
        switch action {
        case .none:
            return
        case .restoreAnchor(let row):
            proxy.scrollTo(row, anchor: .top)
        case .scrollToTail(let animated):
            guard let row = tailRow else { return }
            if animated {
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(row, anchor: .bottom) }
            } else {
                proxy.scrollTo(row, anchor: .bottom)
            }
        }
    }
}

private struct ChatTailPositionKey: PreferenceKey {
    static var defaultValue: CGFloat? { nil }

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// One entry in a turn.
struct ChatEntryRow: View, Equatable {
    let entry: ChatEntry

    var body: some View {
        switch entry {
        case .message(let message):
            ChatMessageRow(message: message)
        case .activity(let group):
            ChatActivityDisclosure(group: group)
        case .event(let event):
            ChatAgentEventRow(event: event)
        case .request(let request):
            ChatRequestCard(request: request)
        case .placeholder(let placeholder):
            ChatPlaceholderRow(text: placeholder.text)
        }
    }
}

// MARK: - Empty

/// What an empty transcript shows depends on why it is empty. Only the
/// states with something to explain say anything; an ordinary empty
/// conversation is a faint mark, and the composer below it is the invitation.
private struct ChatEmptyTranscript: View {
    let phase: ChatPhase
    var showsMark = true

    @Environment(\.chatEmptyMark) private var mark

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                ProgressView("Opening conversation…")
            case .unavailable:
                Label("This conversation is unavailable.", systemImage: "exclamationmark.bubble")
            case .reconnecting:
                Label("Waiting for the connection to return.", systemImage: "antenna.radiowaves.left.and.right")
            case .starting, .idle, .working, .awaitingAnswer, .ended:
                if showsMark {
                    (mark ?? AnyView(Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle)))
                        .foregroundStyle(.quaternary)
                        .accessibilityElement()
                        .accessibilityLabel("No messages yet")
                }
            }
        }
        .chatFont(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// The host app's own mark for a conversation with nothing in it yet.
    /// ChatKit draws it faintly and describes it to VoiceOver.
    public func chatEmptyMark(@ViewBuilder _ mark: () -> some View) -> some View {
        environment(\.chatEmptyMark, AnyView(mark()))
    }
}

private struct ChatEmptyMarkKey: EnvironmentKey {
    static var defaultValue: AnyView? { nil }
}

private extension EnvironmentValues {
    var chatEmptyMark: AnyView? {
        get { self[ChatEmptyMarkKey.self] }
        set { self[ChatEmptyMarkKey.self] = newValue }
    }
}
