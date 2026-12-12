import Foundation

/// Whether something can be done right now.
///
/// The host app decides; ChatKit decides where the control goes and how it
/// looks. An absent control leaves no empty slot behind.
public enum ChatControl: Equatable, Sendable {
    /// Not offered here at all: nothing is drawn.
    case absent
    /// Drawn but off. The reason is a sentence a person can read.
    case disabled(reason: String)
    case enabled

    public var isEnabled: Bool { self == .enabled }

    /// Whether the control is drawn, enabled or not.
    public var isOffered: Bool { self != .absent }

    public var disabledReason: String? {
        if case .disabled(let reason) = self { return reason }
        return nil
    }
}

/// Something only the host app knows how to do, drawn by ChatKit: a "Check
/// again" beside a notice, or an item in the composer's "+" menu. Choosing it
/// emits `ChatIntent.hostAction` with its identifier.
public struct ChatHostAction: Identifiable, Equatable, Sendable {
    /// Unique within the conversation; the host app's own name for the action.
    public let id: String
    public var title: String
    /// An SF Symbol. Nil draws the title alone.
    public var symbolName: String?
    /// What VoiceOver says the action will do.
    public var hint: String?
    public var isDestructive: Bool
    public var control: ChatControl

    public init(
        id: String,
        title: String,
        symbolName: String? = nil,
        hint: String? = nil,
        isDestructive: Bool = false,
        control: ChatControl = .enabled
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.hint = hint
        self.isDestructive = isDestructive
        self.control = control
    }
}

/// One quiet line about the state of things: why sending is off, a dropped
/// connection, a failed dictation. Most are not errors, and `kind` says so.
public struct ChatNotice: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The agent is busy or waiting on the person: nothing is wrong.
        case agentState
        /// The device is not connected to the host right now.
        case connection
        /// Something is unavailable for another reason.
        case unavailable
        /// The conversation can be read but not answered.
        case readOnly
        case information
        /// Something the person asked for did not happen.
        case failure
    }

    public let id: String
    public var kind: Kind
    public var title: String
    public var detail: String?
    /// An SF Symbol that replaces the one for `kind`.
    public var symbolName: String?
    public var actions: [ChatHostAction]

    public init(
        id: String,
        kind: Kind,
        title: String,
        detail: String? = nil,
        symbolName: String? = nil,
        actions: [ChatHostAction] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.actions = actions
    }
}
