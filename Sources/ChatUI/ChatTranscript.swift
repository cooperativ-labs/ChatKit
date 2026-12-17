import ChatCore
import SwiftUI

/// The scrolling transcript: the opening context, turns, history paging, and
/// tail following.
///
/// `ChatTailFollowState` decides when to follow the tail. While paused, the
/// transcript restores the measured position of the reader's logical item.
public struct ChatTranscript: View {
    private let snapshot: ChatSnapshot
    private let onIntent: (ChatIntent) -> Void
    @Environment(\.chatActionContext) private var actionContext
    @State private var standaloneRouter = ChatActionRouter()

    public init(snapshot: ChatSnapshot, onIntent: @escaping (ChatIntent) -> Void) {
        self.snapshot = snapshot
        self.onIntent = onIntent
    }

    public var body: some View {
        let actions = actionContext ?? updateStandaloneRouter()
        // Another conversation starts over: its own scroll position, nothing
        // expanded.
        ChatTranscriptContent(snapshot: snapshot, onIntent: onIntent)
            .id(Identity(conversationID: snapshot.conversationID, unavailable: snapshot.phase == .unavailable))
            .chatControlFont(.body)
            .environment(\.chatActionContext, actions)
    }

    private func updateStandaloneRouter() -> ChatActionContext {
        standaloneRouter.update(snapshot: snapshot, screen: ChatActionScreen(), onIntent: onIntent)
        return ChatActionContext(router: standaloneRouter, scope: standaloneRouter.scope)
    }

    private struct Identity: Hashable {
        let conversationID: String
        let unavailable: Bool
    }
}

private struct ChatTranscriptContent: View {
    let snapshot: ChatSnapshot
    let onIntent: (ChatIntent) -> Void

    @State private var follow = ChatTailFollowState()
    @State private var viewportHeight: CGFloat = 0
    @State private var userIsDragging = false
    @GestureState private var dragIsActive = false
    @State private var tail = ChatTailRowSize()
    @State private var inspection = ChatActivityInspection()
    @State private var reading = ChatReadingAnchorState()
    @State private var readingScroll = ChatReadingScroll()
    #if canImport(UIKit)
    @State private var readingViewport = ChatReadingViewport()
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var paging: ChatPaging { snapshot.paging }

    var body: some View {
        let tailRow = tailRow
        let newestReplyID = snapshot.newestActionReplyID
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // History is lazy. The newest turn is not: a reply
                    // streaming in it can grow or shrink by thousands of
                    // points between frames (a capped fence at large text),
                    // and a lazy stack holding such a row sometimes kept
                    // none of its rows on screen until a touch (coo:1503,
                    // both apps). Its rows join the lazy part when a new
                    // turn starts, and are made again there: a selection in
                    // them is cleared then. Usually the reader's own send
                    // has already cleared it.
                    if hasHistory {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let context = snapshot.openingContext {
                                ChatOpeningContextRow(context: context)
                                    .equatable()
                                    .id(context.id)
                                    .chatReadingMarker(rowID: context.id, .row)
                            }
                            earlierControl
                            ForEach(snapshot.turns.dropLast()) { turn in
                                rows(of: turn, tailRow: tailRow, newestReplyID: newestReplyID)
                            }
                        }
                    }
                    if let newest = snapshot.turns.last {
                        rows(of: newest, tailRow: tailRow, newestReplyID: newestReplyID)
                    }
                    if snapshot.turns.isEmpty, snapshot.openingContext != nil {
                        // The context already fills the screen, so only a
                        // state with something to explain is said beneath it.
                        ChatEmptyTranscript(phase: snapshot.phase, showsMark: false)
                    }
                    if paging.hasNewer {
                        Button("Show newer messages") {
                            readingScroll.cancel()
                            reading.invalidate()
                            onIntent(.loadNewer)
                        }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                    }
                    Color.clear
                        .frame(height: 1)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: ChatReadingGeometryKey.self,
                                    value: .init(tailBottom: geometry.frame(in: .named("conversation.transcript.scroll")).maxY)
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
                .background {
                    #if os(iOS)
                    if #available(iOS 18, *) {
                        ChatPlatformReadingScroll(scroll: readingScroll, drivesPosition: false,
                                                  onMovement: { readingMovementChanged(proxy) })
                    } else {
                        ChatPlatformReadingScroll(scroll: readingScroll, drivesPosition: true,
                                                  onMovement: { readingMovementChanged(proxy) })
                    }
                    #endif
                }
            }
            #if canImport(UIKit)
            .environment(\.chatReadingViewport, readingViewport)
            #endif
            .chatReadingScroll(readingScroll, onMovement: { readingMovementChanged(proxy) })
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
                        #if canImport(UIKit)
                        .background { ChatReadingViewportOrigin(viewport: readingViewport) }
                        #endif
                        // This background is inside the conversation's safe
                        // area insets. Its size defines the unobscured bounds
                        // from the scroll coordinate space's local origin.
                        .preference(
                            key: ChatReadingGeometryKey.self,
                            value: .init(viewport: CGRect(origin: .zero, size: geometry.size))
                        )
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
            // The newest row drew a later snapshot of itself, or anything
            // else that changed its height. A reply's text is drawn after its
            // snapshot arrives, sometimes several snapshots later, so this,
            // not the snapshot, is when a follower is kept at the tail.
            //
            // Shrinking counts too. A correction, or a host's cap that keeps
            // only a reply's start and end, can make the row much shorter
            // while the reader is at the bottom. The lazy stack then has no
            // rows under the new offset and the transcript draws nothing
            // until a touch (coo:1503: Latch and Overlord on phone, keyboard
            // up). Scrolling to the tail again lays the rows out.
            .onPreferenceChange(ChatTailRowHeightKey.self) { measured in
                guard let measured else { return }
                if tail.resized(measured) { keepTailInView(proxy) }
            }
            .onPreferenceChange(ChatReadingGeometryKey.self) { geometry in
                readingScroll.refreshMetrics?()
                readingScroll.observeReaderScroll(isFollowing: follow.isFollowing) { readingMovementChanged(proxy) }
                reading.record(geometry)
                readingScroll.record(geometry)
                if follow.isFollowing || readingScroll.isMoving || !readingScroll.canRestore {
                    reportTail(geometry)
                }
                if !follow.isFollowing, readingScroll.canRestore {
                    restoreReadingPosition(proxy)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .updating($dragIsActive) { _, active, _ in active = true }
                    .onChanged { drag in
                        userIsDragging = true
                        guard !readingScroll.gestureIsMoving,
                              abs(drag.translation.height) >= abs(drag.translation.width) else { return }
                        readingScroll.gestureIsMoving = true
                        readingMovementChanged(proxy)
                    }
            )
            .onChange(of: dragIsActive) { _, active in
                if !active {
                    userIsDragging = false
                    readingScroll.gestureIsMoving = false
                    readingMovementChanged(proxy)
                }
            }
            .accessibilityIdentifier("conversation.transcript")
            .onAppear {
                // Also runs when the conversation comes back from under
                // another screen. A reader who had left the tail stays put.
                guard follow.isFollowing, !paging.hasNewer, let row = tailRow else { return }
                proxy.scrollTo(row, anchor: .bottom)
            }
            .onDisappear {
                readingScroll.cancel()
                readingScroll.stopObservingReaderScroll()
                reading.invalidate()
            }
            .overlay(alignment: .bottomTrailing) {
                if follow.showsJumpToLatest, paging.tailID != nil {
                    Button {
                        readingScroll.cancel()
                        apply(follow.jumpToLatest(reduceMotion: reduceMotion), proxy)
                        reading.followChanged(isFollowing: follow.isFollowing)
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
            .onChange(of: ChatReadingHistoryHead(snapshot)) { old, new in
                if let hint = new.prependHint(after: old, in: snapshot) {
                    if !follow.isFollowing, readingScroll.canRestore {
                        reading.historyPrepended(hint: hint)
                        restoreReadingPosition(proxy)
                    } else if new.prependHint != old.prependHint {
                        apply(follow.historyPrepended(anchorID: snapshot.rowID(containing: hint)), proxy)
                    }
                }
            }
            .onChange(of: paging.tailID) { _, id in
                guard id != nil else { return }
                let action = follow.itemsAppended(tailIsRendered: !paging.hasNewer, reduceMotion: reduceMotion)
                guard !readerIsMoving else {
                    if action != .none { readingScroll.owesTailScroll = true }
                    return
                }
                apply(action, proxy)
            }
        }
    }

    private func readingMovementChanged(_ proxy: ScrollViewProxy) {
        reading.movementChanged(isMoving: readingScroll.isUserMoving)
        if readingScroll.isMoving { readingScroll.cancel() }
        guard !readerIsMoving, readingScroll.owesTailScroll else { return }
        readingScroll.owesTailScroll = false
        keepTailInView(proxy)
    }

    /// A finger is on the transcript, or it still moves from one.
    private var readerIsMoving: Bool { userIsDragging || readingScroll.isMoving }

    private func reportTail(_ geometry: ChatReadingGeometry) {
        guard let bottom = geometry.tailBottom, viewportHeight > 0 else { return }
        let distance: CGFloat
        if !follow.isFollowing, !readingScroll.isMoving, let metrics = readingScroll.metrics {
            distance = metrics.maximumY - metrics.offset.y
        } else {
            distance = bottom - viewportHeight
        }
        follow.viewportMoved(
            distanceFromBottom: max(0, Double(distance)),
            // A flick moves the transcript mostly after the finger has left
            // it. Growth of the tail meanwhile is not the reader leaving.
            isUserDriven: userIsDragging || (readingScroll.isUserMoving && readingScroll.isHeadingToHistory)
        )
        reading.followChanged(isFollowing: follow.isFollowing)
    }

    private func restoreReadingPosition(_ proxy: ScrollViewProxy) {
        readingScroll.enqueue(reading: reading, snapshot: snapshot, realize: { row in
            proxy.scrollTo(row, anchor: .top)
        }, reportTail: reportTail)
    }

    /// Scrolls to the newest row again after it, or the space for it, changed
    /// size. Nothing new arrived, so a reader elsewhere is told nothing. A
    /// scroll of the reader's is never pulled against: if it ends at the
    /// tail, this is done then.
    private func keepTailInView(_ proxy: ScrollViewProxy) {
        guard follow.isFollowing, !paging.hasNewer else { return }
        guard !readerIsMoving else {
            readingScroll.owesTailScroll = true
            return
        }
        apply(.scrollToTail(animated: !reduceMotion), proxy)
    }

    private var tailRow: String? {
        guard let tailID = paging.tailID else { return nil }
        // A text delta usually belongs to the last row itself. Use that
        // identity directly and resolve through the snapshot for nested items.
        if snapshot.turns.last?.entries.last?.id == tailID { return tailID }
        return snapshot.rowID(containing: tailID)
    }

    /// Anything above the newest turn.
    private var hasHistory: Bool {
        snapshot.openingContext != nil || paging.earlier != .none || snapshot.turns.count > 1
    }

    @ViewBuilder
    private func rows(of turn: ChatTurn, tailRow: String?, newestReplyID: String?) -> some View {
        if let prompt = turn.prompt {
            // Equatable rows let a tail update re-render only the row whose
            // content changed.
            ChatMessageRow(message: prompt)
                .equatable()
                .id(prompt.id)
                .modifier(ChatTailRowMeasure(id: prompt.id, isTail: prompt.id == tailRow))
                .chatReadingMarker(rowID: prompt.id, .row)
        }
        ForEach(turn.entries) { entry in
            ChatEntryRow(
                entry: entry, inspection: inspection,
                replyCopyVisible: entry.id == newestReplyID ? snapshot.phase != .working : nil,
                paged: paging.earlier != .none || paging.hasNewer,
                onInspect: {
                    follow.inspectActivity()
                    reading.followChanged(isFollowing: follow.isFollowing)
                }
            )
                .equatable()
                .id(entry.id)
                .environment(\.chatReadingRowID, entry.id)
                .modifier(ChatTailRowMeasure(id: entry.id, isTail: entry.id == tailRow))
                .chatReadingMarker(rowID: entry.id, .row)
        }
    }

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
            readingScroll.willScrollToTail()
            if animated {
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(row, anchor: .bottom) }
            } else {
                proxy.scrollTo(row, anchor: .bottom)
            }
        }
    }
}

/// The newest row's height, measured on that row alone, so history placed
/// above it is not mistaken for growth.
private struct ChatTailRowHeightKey: PreferenceKey {
    static var defaultValue: ChatTailRowSize.Measured? { nil }

    static func reduce(value: inout ChatTailRowSize.Measured?, nextValue: () -> ChatTailRowSize.Measured?) {
        value = nextValue() ?? value
    }
}

private struct ChatTailRowMeasure: ViewModifier {
    let id: String
    let isTail: Bool

    func body(content: Content) -> some View {
        if isTail {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChatTailRowHeightKey.self,
                        value: ChatTailRowSize.Measured(id: id, height: geometry.size.height)
                    )
                }
            }
        } else {
            content
        }
    }
}

/// The last height seen for the newest row. Not observed: it decides
/// whether to scroll, and drawing never depends on it.
@MainActor
final class ChatTailRowSize {
    struct Measured: Equatable {
        let id: String
        let height: CGFloat
    }

    private var last: Measured?

    /// Records `measured`; true when the same row is taller or shorter than
    /// last time, by more than rounding. A new newest row starts from the
    /// height it was first measured at: its arrival is followed elsewhere.
    func resized(_ measured: Measured) -> Bool {
        defer { last = measured }
        guard let last, last.id == measured.id else { return false }
        return abs(measured.height - last.height) > 0.5
    }
}

/// One entry in a turn.
struct ChatEntryRow: View, Equatable {
    let entry: ChatEntry
    let inspection: ChatActivityInspection
    var replyCopyVisible: Bool?
    let paged: Bool
    let onInspect: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.entry == rhs.entry, lhs.replyCopyVisible == rhs.replyCopyVisible else { return false }
        switch lhs.entry {
        case .activity, .event: return lhs.inspection === rhs.inspection && lhs.paged == rhs.paged
        default: return true
        }
    }

    var body: some View {
        switch entry {
        case .message(let message):
            ChatMessageRow(message: message, replyCopyVisible: replyCopyVisible)
        case .activity(let group):
            ChatActivityDisclosure(group: group, inspection: inspection, paged: paged, onInspect: onInspect)
        case .event(let event):
            ChatAgentEventRow(event: event, inspection: inspection, paged: paged, onInspect: onInspect)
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
