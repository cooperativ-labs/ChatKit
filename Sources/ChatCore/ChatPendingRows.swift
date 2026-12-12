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
public struct ChatWaitingMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String
    /// Sends it into the running turn, which `ChatTurnControls.turnID` names.
    public var steer: ChatControl
    /// Returns it to the composer.
    public var edit: ChatControl
    public var remove: ChatControl
    /// Why the last change to it did not happen.
    public var failure: String?

    public init(
        id: String,
        text: String,
        steer: ChatControl = .absent,
        edit: ChatControl = .enabled,
        remove: ChatControl = .enabled,
        failure: String? = nil
    ) {
        self.id = id
        self.text = text
        self.steer = steer
        self.edit = edit
        self.remove = remove
        self.failure = failure
    }
}
