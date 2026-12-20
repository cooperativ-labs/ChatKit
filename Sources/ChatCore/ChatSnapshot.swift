import Foundation

/// Everything a conversation shows, read from the host app once per update.
///
/// The host app builds a new one whenever something changes. ChatKit keeps
/// only what belongs to the view: focus, expansion, scroll position and
/// half-written answers.
public struct ChatSnapshot: Equatable, Sendable {
    /// Which conversation this is. Every other identifier is scoped to it,
    /// and ChatKit drops its own state when it changes.
    public let conversationID: String
    public var phase: ChatPhase
    /// What is going on in a few words, for the host app's own chrome.
    public var statusLine: String?
    /// Lines pinned above the transcript.
    public var banners: [ChatNotice]
    /// What the conversation is about, when it began somewhere else.
    public var openingContext: ChatOpeningContext?
    public var turns: [ChatTurn]
    public var paging: ChatPaging
    public var turnControls: ChatTurnControls
    /// Tasks the agent left running behind the conversation.
    public var backgroundTaskCount: Int
    /// Other facts about the session in a line, such as effort, permission
    /// mode and cost. A host that sets `modelName` or `contextUsage` leaves
    /// those out of it.
    public var sessionFacts: String?
    /// Sends whose outcome needs the person.
    public var operations: [ChatOperation]
    /// Messages waiting for the agent, oldest first.
    public var waiting: [ChatWaitingMessage]
    /// Drafts sent into the running turn and not yet confirmed. They are
    /// shown apart from `waiting` and never counted with it.
    public var pendingSteers: [ChatPendingSteer]
    public var input: ChatInput
    /// Which contextual actions the host app offers on delivered messages.
    public var messageActions: ChatMessageActions
    /// The host's confirmed active request when its history row is outside
    /// the rendered window. Supply the actual mapped request, with current
    /// eligibility and answer attempt, and clear it on resolution or loss
    /// of access. This value never creates a transcript row.
    public var offWindowPendingRequest: ChatRequest? = nil
    /// The model, as a person would read it. Drawn as a chip.
    public var modelName: String? = nil
    /// How full the model's context is. Nil when the host does not know,
    /// which draws no meter rather than an empty one.
    public var contextUsage: ChatContextUsage? = nil

    public init(
        conversationID: String,
        phase: ChatPhase,
        statusLine: String? = nil,
        banners: [ChatNotice] = [],
        openingContext: ChatOpeningContext? = nil,
        turns: [ChatTurn] = [],
        paging: ChatPaging = ChatPaging(),
        turnControls: ChatTurnControls = ChatTurnControls(),
        backgroundTaskCount: Int = 0,
        sessionFacts: String? = nil,
        operations: [ChatOperation] = [],
        waiting: [ChatWaitingMessage] = [],
        pendingSteers: [ChatPendingSteer] = [],
        input: ChatInput,
        messageActions: ChatMessageActions = ChatMessageActions()
    ) {
        self.conversationID = conversationID
        self.phase = phase
        self.statusLine = statusLine
        self.banners = banners
        self.openingContext = openingContext
        self.turns = turns
        self.paging = paging
        self.turnControls = turnControls
        self.backgroundTaskCount = backgroundTaskCount
        self.sessionFacts = sessionFacts
        self.operations = operations
        self.waiting = waiting
        self.pendingSteers = pendingSteers
        self.input = input
        self.messageActions = messageActions
    }

    /// The waiting messages and pending steers in a line.
    public var waitingSummary: ChatWaitingSummary {
        ChatWaitingSummary(waiting: waiting, pendingSteers: pendingSteers)
    }

    /// What to show once access to a conversation is lost: the reason, and
    /// nothing that was said in it.
    public static func accessLost(conversationID: String, reason: ChatNotice) -> ChatSnapshot {
        ChatSnapshot(conversationID: conversationID, phase: .unavailable, input: .readOnly(reason))
    }

    /// The one request to answer, if any. A rendered active row supplies the
    /// footer when present. Otherwise the host can supply an off-window value.
    public var pendingRequest: ChatRequest? {
        var fallback = offWindowPendingRequest
        for turn in turns.reversed() {
            for entry in turn.entries.reversed() {
                guard case .request(let request) = entry else { continue }
                if request.isAwaitingAnswer { return request }
                if request.requestID == fallback?.requestID { fallback = nil }
            }
        }
        return fallback?.isAwaitingAnswer == true ? fallback : nil
    }

    /// What the bottom of the conversation offers. A pending request takes
    /// the composer's place and gives it back when it clears. A reader who
    /// cannot answer keeps the reason instead.
    public var footer: ChatFooter {
        switch input {
        case .readOnly(let notice): return .readOnly(notice)
        case .composer(let composer): return pendingRequest.map(ChatFooter.request) ?? .composer(composer)
        }
    }

    /// The row an item is drawn in. A tool call has no row of its own; it is
    /// drawn inside its activity group. Scroll targets go through this, so an
    /// anchor that names a tool still lands on something on screen.
    public func rowID(containing itemID: String) -> String? {
        for turn in turns {
            if turn.prompt?.id == itemID { return itemID }
            if let entry = turn.entries.first(where: { $0.contains(itemID) }) { return entry.id }
        }
        return nil
    }

    /// Whether opening the conversation should raise the keyboard.
    ///
    /// Only when a message could go through, and only when the next move is
    /// the person's: a fresh conversation, or one whose newest turn is their
    /// own words still waiting on nothing. Arriving at an agent's reply, the
    /// person is there to read, and a keyboard would cover what they came for.
    public var shouldFocusOnOpen: Bool {
        guard case .composer(let composer) = footer, composer.submit.reachesHost else { return false }
        guard let last = turns.last else { return true }
        if let entry = last.entries.last {
            if case .message(let message) = entry { return message.role == .user }
            return false
        }
        return last.prompt?.role == .user
    }
}

/// What the host reported, not what the agent might be doing: a quiet network
/// is not "thinking", and a quiet turn is not "complete".
public enum ChatPhase: Equatable, Sendable {
    /// Nothing is known about the conversation yet.
    case connecting
    /// The agent is starting. It may already take a first message.
    case starting
    case idle
    case working
    case awaitingAnswer
    /// The agent has exited; what was said stays readable.
    case ended
    /// The connection dropped and is being re-established.
    case reconnecting
    /// The conversation cannot be shown.
    case unavailable
}

/// Text that came before the conversation and explains it, such as the
/// instruction an agent was started with. It leads the transcript. It is not
/// a message: it has no item on the host, is never sent and is not a turn.
public struct ChatOpeningContext: Identifiable, Equatable, Sendable {
    /// Must not collide with an item's identifier.
    public let id: String
    /// A short heading, such as "Objective · coo:12".
    public var label: String
    public var text: String

    public init(id: String = "chat.opening-context", label: String, text: String) {
        self.id = id
        self.label = label
        self.text = text
    }
}

/// Which part of the history is shown, and what is beyond it.
public struct ChatPaging: Equatable, Sendable {
    public enum Earlier: Equatable, Sendable {
        /// The transcript starts at the beginning.
        case none
        /// Earlier rows are at hand and only need showing.
        case ready
        /// Earlier rows have to be fetched.
        case onHost
        /// There are earlier rows this device will not hold.
        case limitReached
    }

    public var earlier: Earlier
    /// The newest rows are not shown, so there is no tail to follow.
    public var hasNewer: Bool
    /// The newest item, which can be inside a row. A change means something
    /// was appended.
    public var tailID: String?
    /// The item that was first before the last history page arrived. A change
    /// means the reader's place has to be restored to it.
    public var prependAnchorID: String?

    public init(
        earlier: Earlier = .none,
        hasNewer: Bool = false,
        tailID: String? = nil,
        prependAnchorID: String? = nil
    ) {
        self.earlier = earlier
        self.hasNewer = hasNewer
        self.tailID = tailID
        self.prependAnchorID = prependAnchorID
    }
}

/// What can be done to the turn the agent is working on.
public struct ChatTurnControls: Equatable, Sendable {
    /// The running turn, when the host names it. Intents carry it back, so a
    /// late tap cannot reach a newer turn.
    public var turnID: String?
    /// Stops the turn. It never ends the session.
    public var cancel: ChatControl
    /// What became of the last attempt to stop.
    public var cancelStatus: String?
    /// Sends the draft into the running turn. Needs `turnID`.
    public var steer: ChatControl

    public init(
        turnID: String? = nil,
        cancel: ChatControl = .absent,
        cancelStatus: String? = nil,
        steer: ChatControl = .absent
    ) {
        self.turnID = turnID
        self.cancel = cancel
        self.cancelStatus = cancelStatus
        self.steer = steer
    }
}

/// What the person can write with when no request is pending.
public enum ChatInput: Equatable, Sendable {
    case composer(ChatComposerState)
    /// The conversation can only be read. The notice says why.
    case readOnly(ChatNotice)
}

/// What the bottom of the conversation shows right now.
public enum ChatFooter: Equatable, Sendable {
    case composer(ChatComposerState)
    /// Answer controls in the composer's place. The draft is kept.
    case request(ChatRequest)
    case readOnly(ChatNotice)
}
