import Foundation

/// One exchange: the person's message, then everything that followed it until
/// the next one. A window that begins mid-exchange has a turn with no prompt.
///
/// A turn only knows whether it is the newest one, never whether it is
/// finished: hosts do not report a turn boundary.
public struct ChatTurn: Identifiable, Equatable, Sendable {
    /// Stable while the turn grows. It can equal the prompt's identifier, so
    /// it names the turn and is never a scroll target.
    public let id: String
    public var prompt: ChatMessage?
    public var entries: [ChatEntry]
    public var isNewest: Bool

    public init(id: String, prompt: ChatMessage? = nil, entries: [ChatEntry] = [], isNewest: Bool = false) {
        self.id = id
        self.prompt = prompt
        self.entries = entries
        self.isNewest = isNewest
    }
}

/// One row in a turn. Its identifier must not change while the row streams:
/// tail following and the reader's place depend on it.
public enum ChatEntry: Identifiable, Equatable, Sendable {
    case message(ChatMessage)
    /// A run of tool calls, drawn as one disclosure.
    case activity(ChatActivityGroup)
    /// A subagent, plan, task list, reasoning summary, notice or file change.
    case event(ChatAgentEvent)
    case request(ChatRequest)
    /// Something this version cannot present. Shown, not hidden: a gap in the
    /// transcript would be worse than an honest placeholder.
    case placeholder(ChatPlaceholder)

    public var id: String {
        switch self {
        case .message(let message): message.id
        case .activity(let group): group.id
        case .event(let event): event.id
        case .request(let request): request.id
        case .placeholder(let placeholder): placeholder.id
        }
    }

    /// Whether this row draws the item, directly or somewhere inside it.
    public func contains(_ itemID: String) -> Bool {
        if id == itemID { return true }
        switch self {
        case .activity(let group): return group.tools.contains { $0.id == itemID }
        case .event(let event): return event.contains(itemID)
        case .message, .request, .placeholder: return false
        }
    }
}

/// A row for content this version cannot draw. The host app supplies the
/// words, because what to update is its own name.
public struct ChatPlaceholder: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public enum ChatMessageRole: Equatable, Sendable {
    case user
    case assistant
    /// A role this version does not know; drawn like the agent's prose.
    case other(String)
}

/// How a message the person sent stands, when it is worth a word. A message
/// that simply arrived has no delivery state.
public enum ChatDelivery: Equatable, Sendable {
    case sending
    case queued
    /// The host did not take it.
    case notSent
    /// The host took it and could not deliver it.
    case notDelivered
    /// No outcome can be established; the person decides.
    case notConfirmed
    /// It may or may not have arrived.
    case unknown

    public var caption: String {
        switch self {
        case .sending: "Sending…"
        case .queued: "Queued"
        case .notSent: "Not sent"
        case .notDelivered: "Not delivered"
        case .notConfirmed: "Not confirmed"
        case .unknown: "Delivery unknown"
        }
    }
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public let role: ChatMessageRole
    /// Markdown for the agent's messages, plain text for the person's.
    public let text: String
    public let delivery: ChatDelivery?
    /// When a user-role message is harness markup rather than prose (a
    /// background task reporting back, another agent writing, a shell or
    /// slash command), what it says, so the row can draw a card.
    public let envelope: ChatEnvelope?

    public init(id: String, role: ChatMessageRole, text: String, delivery: ChatDelivery? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.delivery = delivery
        envelope = role == .user ? ChatEnvelope.parse(text) : nil
    }
}
