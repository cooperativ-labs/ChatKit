import Foundation

/// A send whose outcome needs the person. Refused and uncertain sends look
/// different and offer different ways out; every way out that sends is a new
/// message, and none happens without an explicit tap.
public struct ChatOperation: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The host did not take it. Nothing was delivered.
        case refused
        /// It may have been delivered.
        case uncertain
        /// No outcome can be established; the person decides.
        case needsReview
    }

    public enum Action: Equatable, Sendable {
        /// Put the text back in the composer.
        case edit
        /// Send the same text as a new message.
        case sendAgain
        /// Ask the host what became of it. Never sends.
        case checkAgain
        case copyText
        /// Forget this record.
        case dismiss
    }

    public let id: String
    /// Empty when the text was not kept, as after a relaunch.
    public var text: String
    public var kind: Kind
    public var title: String
    public var detail: String
    /// What the host app permits, in the order to show it.
    public var actions: [Action]

    public init(id: String, text: String, kind: Kind, title: String, detail: String, actions: [Action]) {
        self.id = id
        self.text = text
        self.kind = kind
        self.title = title
        self.detail = detail
        self.actions = actions
    }

    public func label(for action: Action) -> String {
        switch action {
        case .edit: "Edit"
        // Past an uncertain outcome, the label says a second copy may arrive.
        case .sendAgain: kind == .refused ? "Send again" : "Send as new message"
        case .checkAgain: "Check again"
        case .copyText: "Copy text"
        case .dismiss: "Dismiss"
        }
    }
}

/// A message waiting for the agent, wherever it waits. It is drawn above the
/// field and must not also appear in the transcript.
///
/// The host app owns the queue: it decides the order, flushes the head when
/// the agent is ready and carries out every change. ChatKit only draws the
/// rows in the order given and reports what the person chose.
public struct ChatWaitingMessage: Identifiable, Equatable, Sendable {
    /// Where a message waits, as far as the host app has established it.
    /// A message only says it is on the host once the host has confirmed it.
    public enum Location: Equatable, Hashable, Sendable {
        /// Not known, or the host app does not say. Nothing is shown.
        case unknown
        /// Held on this device until the host can take it.
        case device
        /// The host has it and holds it until the agent is ready.
        case host

        /// A few words for a person, or nil when there is nothing to say.
        public var label: String? {
            switch self {
            case .unknown: nil
            case .device: "On this device"
            case .host: "On host"
            }
        }
    }

    /// A change to the message the host app has started and not finished.
    /// The row stays where it is, counted once, until the change settles.
    public enum Activity: Equatable, Sendable {
        /// Nothing is happening to it beyond waiting its turn.
        case waiting
        /// Being taken back into the draft.
        case withdrawing
        case removing
        /// Being sent into the running turn.
        case steering
        /// The host app is asking what became of an earlier change.
        case checking

        /// A short status line, or nil while the message simply waits.
        public var label: String? {
            switch self {
            case .waiting: nil
            case .withdrawing: "Returning to draft…"
            case .removing: "Removing…"
            case .steering: "Steering…"
            case .checking: "Checking…"
            }
        }
    }

    public let id: String
    public var text: String
    /// Sends it into the running turn, which `ChatTurnControls.turnID` names.
    public var steer: ChatControl
    /// Returns it to the composer.
    public var edit: ChatControl
    public var remove: ChatControl
    /// Why the last change to it did not happen.
    public var failure: String?
    /// Where it waits. Older hosts leave it unknown.
    public var location: Location
    /// What is being done to it right now.
    public var activity: Activity

    public init(
        id: String,
        text: String,
        steer: ChatControl = .absent,
        edit: ChatControl = .enabled,
        remove: ChatControl = .enabled,
        failure: String? = nil,
        location: Location = .unknown,
        activity: Activity = .waiting
    ) {
        self.id = id
        self.text = text
        self.steer = steer
        self.edit = edit
        self.remove = remove
        self.failure = failure
        self.location = location
        self.activity = activity
    }
}

extension ChatWaitingMessage {
    /// Why queue actions that depend on an answer first are off.
    public static let answerFirstReason = "Answer the request first."
    /// Why a row's controls are off while a change to it is under way.
    public static let changingReason = "A change to this message is already under way."

    /// Why nothing can be taken back into the draft right now, or nil when it
    /// can: returned text must not mix with files, a quote, dictation or a
    /// message still being submitted.
    ///
    /// - Parameter composer: the composer on screen, or nil when a request or
    ///   a read-only notice has its place.
    public static func editConflict(composer: ChatComposerState?, hasQuote: Bool) -> String? {
        guard let composer else { return answerFirstReason }
        return switch composer.recording.phase {
        case .preparing, .listening, .transcribing: "Finish dictation before editing."
        default:
            if composer.isSubmitting || !composer.isEditable {
                "Wait for the current message to finish sending."
            } else if !composer.attachments.items.isEmpty {
                "Send or remove the staged files before editing."
            } else if hasQuote {
                "Send or remove the quote before editing."
            } else {
                nil
            }
        }
    }

    /// The row with the controls the screen's state rules out turned off. It
    /// never offers a control the host app left absent, and never turns one on.
    ///
    /// - Parameters:
    ///   - requestPending: a request has the composer's place, so nothing can
    ///     be steered.
    ///   - editConflict: why the draft cannot take returned text.
    public func holding(requestPending: Bool, editConflict: String?) -> ChatWaitingMessage {
        func held(_ control: ChatControl, _ reason: String?) -> ChatControl {
            guard let reason, control.isEnabled else { return control }
            return .disabled(reason: reason)
        }
        let changing = activity == .waiting ? nil : Self.changingReason
        var row = self
        row.steer = held(steer, changing ?? (requestPending ? Self.answerFirstReason : nil))
        row.edit = held(edit, changing ?? editConflict)
        row.remove = held(remove, changing)
        return row
    }
}

/// The draft sent into the running turn, while the host app waits to hear
/// that the turn took it. It is not a waiting message: it never joins the
/// queue's count or order, and it is not delivered history until the
/// transcript shows it.
///
/// Only its status is shown. A steer that is refused or whose outcome cannot
/// be established becomes a `ChatOperation` instead.
public struct ChatPendingSteer: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Sent; the turn has not confirmed it yet.
        case steering
        /// The connection came back and the host app is asking what became of it.
        case checking

        public var label: String {
            switch self {
            case .steering: "Steering…"
            case .checking: "Checking…"
            }
        }
    }

    /// The host app's operation identifier for the steer, unique within the
    /// conversation. Never a queued message's identifier.
    public let id: String
    public var status: Status

    public init(id: String, status: Status = .steering) {
        self.id = id
        self.status = status
    }
}

/// What the waiting messages add up to, in a line: how many, which goes next,
/// where they wait and whether anything needs the person. It reads the rows
/// as the host app gave them and decides nothing about them.
public struct ChatWaitingSummary: Equatable, Sendable {
    /// Waiting messages, each counted once whatever is being done to it.
    /// Pending draft steers are not among them.
    public let count: Int
    /// The first message in the host app's order.
    public let next: ChatWaitingMessage?
    /// Where they wait when every message waits in the same known place.
    /// Nil when they are mixed, or when any location is unknown.
    public let location: ChatWaitingMessage.Location?
    /// Messages whose last change did not happen.
    public let failureCount: Int
    /// Messages with a change under way.
    public let changingCount: Int
    /// Draft steers still waiting for the turn to confirm them.
    public let pendingSteerCount: Int

    public init(waiting: [ChatWaitingMessage], pendingSteers: [ChatPendingSteer] = []) {
        count = waiting.count
        next = waiting.first
        let locations = Set(waiting.map(\.location))
        location = locations.count == 1 && !locations.contains(.unknown) ? locations.first : nil
        failureCount = waiting.filter { $0.failure != nil }.count
        changingCount = waiting.filter { $0.activity != .waiting }.count
        pendingSteerCount = pendingSteers.count
    }

    /// Nothing waits and nothing is being steered: there is nothing to show.
    public var isEmpty: Bool { count == 0 && pendingSteerCount == 0 }

    /// A failure the person should see even with the list collapsed.
    public var hasProblems: Bool { failureCount > 0 }

    /// "2 queued", or nil when nothing waits.
    public var countLabel: String? { count == 0 ? nil : "\(count) queued" }

    /// "1 change failed", or nil when nothing did.
    public var problemLabel: String? {
        switch failureCount {
        case 0: nil
        case 1: "1 change failed"
        default: "\(failureCount) changes failed"
        }
    }

    /// What to say aloud once when the queue goes from `previous` to this,
    /// or nil when nothing worth saying changed. A redraw says nothing.
    public func announcement(after previous: ChatWaitingSummary) -> String? {
        if failureCount > previous.failureCount { return "A queued message could not be changed." }
        if pendingSteerCount > previous.pendingSteerCount { return "Steering…" }
        if count != previous.count { return countLabel ?? "Nothing queued" }
        return nil
    }
}
