import ChatCore
import Foundation
import Observation

/// When a streamed message's newest snapshot is parsed and shown.
///
/// A host may publish a growing reply hundreds of times a second. Drawing
/// each snapshot costs a layout pass of the whole reply, so a burst would
/// keep the main thread busy and the screen behind. This decides, per
/// rendered message:
///
/// * The first content is shown at once, in the update that brought it.
///   A row a host opens empty, or with only whitespace, has shown nothing
///   yet, so its first words are shown at once too.
/// * After that, at most one parse runs at a time, off the main actor, and
///   at most one snapshot waits: a newer one replaces it. A parse starts no
///   sooner than `interval` after the last commit was drawn, so commits are
///   at least that far apart however fast snapshots arrive, and the main
///   thread is free between them even when drawing one takes longer.
/// * The newest snapshot is always shown in the end (the trailing flush).
/// * A finished parse is shown if its text is still what is wanted, or an
///   earlier state of it: the newest snapshot extends it byte for byte.
///   Appends that never pause therefore still show progress, always
///   forwards.
/// * Anything else is stale and dropped: the message shrank or was
///   corrected, replaced or reused for other text while the parse ran. The
///   correction is parsed next, so it takes precedence over the older
///   result.
///
/// Pure state: the caller supplies the time, runs the actions it returns
/// and reports back. Every comparison is on UTF-8 bytes.
struct ChatMarkdownPacing {
    /// What a parse was asked to read. `number` tells one parse from another
    /// even when they read the same bytes.
    struct Ticket: Equatable {
        let number: Int
        let text: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.number == rhs.number && ChatMarkdownIdentity.bytesEqual(lhs.text, rhs.text)
        }
    }

    enum Action: Equatable {
        /// Show this text now, parsed on the caller's actor: nothing has
        /// been shown yet.
        case showNow
        /// Parse the ticket's text off the main actor, then call `finished`.
        case parse(Ticket)
        /// Call `woke` at this time, in nanoseconds.
        case wake(at: UInt64)
        /// Call `drawn` once the commit just made has reached the screen.
        case awaitDrawn
    }

    enum Outcome: Equatable {
        /// Show the ticket's result.
        case commit
        /// Drop the result: the text it was parsed from no longer leads to
        /// what is wanted.
        case discard
    }

    /// The shortest time between two commits: about two frames at 60 Hz.
    static let defaultInterval: UInt64 = 33_000_000

    let interval: UInt64

    /// The newest snapshot.
    private(set) var wanted: String?
    /// What is on screen, or about to be.
    private(set) var shown: String?
    /// A commit is being drawn; nothing new starts until it has been.
    private(set) var isDrawing = false
    /// The parse in flight.
    private(set) var active: Ticket?
    private(set) var lastCommit: UInt64?
    /// The wake already asked for, so a burst asks once.
    private(set) var wakeAt: UInt64?
    private var nextNumber = 0

    init(interval: UInt64 = Self.defaultInterval) {
        self.interval = interval
    }

    /// Whether the newest snapshot is still waiting to be shown.
    var isPending: Bool { wanted != nil && !ChatMarkdownIdentity.bytesEqual(wanted, shown) }

    /// A new snapshot arrived.
    mutating func submit(_ text: String, now: UInt64) -> [Action] {
        if ChatMarkdownIdentity.bytesEqual(wanted, text) { return [] }
        wanted = text
        if active == nil, shown.map(Self.isBlank) ?? true {
            shown = text
            lastCommit = now
            return [.showNow]
        }
        // A parse in flight finishes first; what it finds decides what is
        // parsed next. Only one runs at a time.
        if active != nil || isDrawing { return [] }
        return next(now: now)
    }

    /// The parse for `ticket` finished.
    mutating func finished(_ ticket: Ticket, now: UInt64) -> (Outcome, [Action]) {
        // A parse from before `cancel`, or one already superseded.
        guard let active, active.number == ticket.number else { return (.discard, []) }
        self.active = nil
        guard let wanted else { return (.discard, []) }
        // The newest snapshot, or an earlier state of it: shown, and what
        // arrived meanwhile is caught up with once it has been drawn.
        if wanted.utf8.starts(with: ticket.text.utf8) {
            commit(ticket.text, now: now)
            return (.commit, [.awaitDrawn])
        }
        return (.discard, next(now: now))
    }

    /// The last commit reached the screen.
    mutating func drawn(now: UInt64) -> [Action] {
        guard isDrawing else { return [] }
        isDrawing = false
        lastCommit = now
        return active == nil ? next(now: now) : []
    }

    /// The wake asked for has come.
    mutating func woke(now: UInt64) -> [Action] {
        if let wakeAt, now < wakeAt { return [] }
        wakeAt = nil
        guard active == nil, !isDrawing else { return [] }
        return next(now: now)
    }

    /// Forget everything in flight or waiting: the view went away, or its
    /// conversation did. Results that still arrive are discarded.
    mutating func cancel() {
        active = nil
        wakeAt = nil
        wanted = shown
    }

    /// Text with nothing to draw: no block is made of it.
    private static func isBlank(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
    }

    private mutating func commit(_ text: String, now: UInt64) {
        shown = text
        lastCommit = now
        isDrawing = true
    }

    /// Parses the newest snapshot now, or asks to be woken when it may.
    private mutating func next(now: UInt64) -> [Action] {
        guard isPending, !isDrawing, let wanted else { return [] }
        let due = (lastCommit ?? 0) &+ interval
        if now >= due {
            wakeAt = nil
            let ticket = Ticket(number: nextNumber, text: wanted)
            nextNumber += 1
            active = ticket
            return [.parse(ticket)]
        }
        if wakeAt == due { return [] }
        wakeAt = due
        return [.wake(at: due)]
    }
}

/// Runs `ChatMarkdownPacing` for one rendered message: parses off the main
/// actor, matches and commits on it, and tells SwiftUI when the blocks
/// changed. It lives in the view's state, so it goes away with its row or
/// its conversation; work still in flight then finds nothing to update.
@MainActor
@Observable
final class ChatMarkdownFeed {
    /// Runs the work the pacing asks for. Replaced in tests, which run it
    /// by hand in any order.
    struct Scheduler {
        var now: () -> UInt64
        /// Parses `text` off the main actor and hands the result back on it.
        var parse: (_ text: String, _ done: @escaping @MainActor ([ChatMarkdown.SourcedBlock], UInt64) -> Void) -> Void
        /// Calls back on the main actor after `nanoseconds`.
        var wake: (_ nanoseconds: UInt64, _ done: @escaping @MainActor () -> Void) -> Void

        static let live = Scheduler(
            now: { DispatchTime.now().uptimeNanoseconds },
            parse: { text, done in
                Task.detached(priority: .userInitiated) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let parsed = ChatMarkdown.sourcedBlocks(from: text)
                    let duration = DispatchTime.now().uptimeNanoseconds - start
                    await done(parsed, duration)
                }
            },
            wake: { nanoseconds, done in
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    done()
                }
            }
        )
    }

    /// Bumped on every commit made outside a view update, so the view that
    /// reads it is drawn again.
    private(set) var version = 0

    @ObservationIgnored let identity = ChatMarkdownIdentity()
    @ObservationIgnored private var pacing: ChatMarkdownPacing
    @ObservationIgnored private let scheduler: Scheduler

    /// How long after a commit to ask whether it has been drawn.
    static let afterDrawing: UInt64 = 1_000_000

    init(scheduler: Scheduler = .live, interval: UInt64 = ChatMarkdownPacing.defaultInterval) {
        self.scheduler = scheduler
        pacing = ChatMarkdownPacing(interval: interval)
    }

    /// The blocks to draw while `text` is the newest snapshot: those of the
    /// last snapshot shown, which is `text` itself unless a burst is still
    /// being caught up with. Called from the view's body; it changes nothing
    /// the body observes.
    func entries(for text: String) -> [ChatMarkdownIdentity.Entry] {
        let actions = pacing.submit(text, now: scheduler.now())
        if actions.contains(.showNow) {
            _ = identity.update(text)
            ChatRenderProbe.committed?(text.utf8.count)
        }
        perform(actions)
        return identity.entries
    }

    /// Whether a snapshot is waiting or being parsed.
    var isCatchingUp: Bool { pacing.isPending }

    /// Drops what is in flight or waiting. A result that arrives later is
    /// discarded.
    func cancel() {
        pacing.cancel()
    }

    private func perform(_ actions: [ChatMarkdownPacing.Action]) {
        for action in actions {
            switch action {
            case .showNow:
                continue
            case .awaitDrawn:
                // A commit is drawn at the end of the main thread's turn; a
                // timer fires no sooner than the turn after.
                scheduler.wake(Self.afterDrawing) { [weak self] in
                    guard let self else { return }
                    perform(pacing.drawn(now: scheduler.now()))
                }
            case .parse(let ticket):
                scheduler.parse(ticket.text) { [weak self] parsed, duration in
                    self?.finished(ticket, parsed, duration: duration)
                }
            case .wake(let time):
                let now = scheduler.now()
                scheduler.wake(time > now ? time - now : 0) { [weak self] in
                    guard let self else { return }
                    perform(pacing.woke(now: max(scheduler.now(), time)))
                }
            }
        }
    }

    private func finished(_ ticket: ChatMarkdownPacing.Ticket, _ parsed: [ChatMarkdown.SourcedBlock], duration: UInt64) {
        ChatRenderProbe.report(.backgroundParse, duration: duration, size: ticket.text.utf8.count)
        let (outcome, actions) = pacing.finished(ticket, now: scheduler.now())
        if outcome == .commit {
            _ = ChatRenderProbe.measure(.commit, size: ticket.text.utf8.count) {
                identity.apply(parsed, of: ticket.text)
            }
            ChatRenderProbe.committed?(ticket.text.utf8.count)
            version += 1
        }
        perform(actions)
    }
}
