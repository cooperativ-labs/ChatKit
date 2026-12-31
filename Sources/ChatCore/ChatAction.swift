import Foundation

/// One entry in a contextual menu. Its kind identifies it within the menu.
public struct ChatAction: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable {
        case copyMessage, copyCode, copyText, showDetails, useAsDraft, steer, edit, remove
    }

    public enum Group: Int, Sendable {
        case content, message, queue, destructive
    }

    public let kind: Kind
    public let control: ChatControl
    public let confirmation: ChatActionConfirmation?
    private let showsDetails: Bool

    public var id: Kind { kind }
    public var isDestructive: Bool { kind == .remove }

    public var title: String {
        switch kind {
        case .copyMessage: "Copy message"
        case .copyCode: "Copy code"
        case .copyText: "Copy text"
        case .showDetails: showsDetails ? "Hide details" : "Show details"
        case .useAsDraft: "Use as draft"
        case .steer: "Steer"
        case .edit: "Edit"
        case .remove: "Delete"
        }
    }

    public var symbolName: String {
        switch kind {
        case .copyMessage, .copyCode, .copyText: "doc.on.doc"
        case .showDetails: "list.bullet.indent"
        case .useAsDraft: "square.and.pencil"
        case .steer: "arrow.turn.down.right"
        case .edit: "pencil"
        case .remove: "trash"
        }
    }

    public var group: Group {
        switch kind {
        case .copyCode, .showDetails: .content
        case .copyMessage, .copyText, .useAsDraft: .message
        case .steer, .edit: .queue
        case .remove: .destructive
        }
    }

    fileprivate init(
        _ kind: Kind,
        control: ChatControl = .enabled,
        confirmation: ChatActionConfirmation? = nil,
        showsDetails: Bool = false
    ) {
        self.kind = kind
        self.control = control
        self.confirmation = confirmation
        self.showsDetails = showsDetails
    }
}

public struct ChatActionConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
    public let confirmLabel: String

    fileprivate init(
        title: String = "Add to the end of your draft?",
        message: String,
        confirmLabel: String = "Add to draft"
    ) {
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
    }
}

/// A target's identifiers are scoped to the current snapshot's conversation.
public enum ChatActionTarget: Equatable, Sendable {
    case message(id: String)
    /// A code block in the rendered Markdown. A zero-based opening fence line
    /// lets a presenter verify the specific block still exists.
    case code(messageID: String, blockStartLine: Int? = nil)
    case tool(id: String)
    case waiting(id: String)
}

/// Actions the host can carry out for this conversation.
public struct ChatMessageActions: Equatable, Sendable {
    public var useAsDraft: ChatControl

    public init(useAsDraft: ChatControl = .absent) {
        self.useAsDraft = useAsDraft
    }
}

/// State held by the presenter, supplied afresh when resolving a menu action.
public struct ChatActionScreen: Equatable, Sendable {
    public var draftHasWords: Bool
    public var hasQuote: Bool
    /// Whether the targeted tool's details are already shown.
    public var showsToolDetails: Bool

    public init(draftHasWords: Bool = false, hasQuote: Bool = false, showsToolDetails: Bool = false) {
        self.draftHasWords = draftHasWords
        self.hasQuote = hasQuote
        self.showsToolDetails = showsToolDetails
    }
}

public enum ChatActionMenu {
    /// Actions in display order, with absent controls omitted.
    public static func actions(
        for target: ChatActionTarget, in snapshot: ChatSnapshot, screen: ChatActionScreen = ChatActionScreen()
    ) -> [ChatAction] {
        switch target {
        case .message(let id):
            guard let message = snapshot.actionMessage(id: id), message.envelope == nil else { return [] }
            return [.init(.copyMessage)] + draftActions(for: message, in: snapshot, screen: screen)
        case .code(let messageID, let startLine):
            guard let message = snapshot.actionMessage(id: messageID),
                  message.role != .user,
                  ChatMarkdown.sourcedBlocks(from: message.text).contains(where: { block in
                      guard case .code = block.block else { return false }
                      return startLine == nil || startLine == block.lines.lowerBound
                  }) else { return [] }
            return [.init(.copyCode), .init(.copyMessage)]
        case .tool(let id):
            guard snapshot.actionTool(id: id) != nil else { return [] }
            return [.init(.showDetails, showsDetails: screen.showsToolDetails), .init(.copyText)]
        case .waiting(let id):
            guard let message = snapshot.waiting.first(where: { $0.id == id }) else { return [] }
            return waitingActions(for: message, footer: snapshot.footer, screen: screen)
        }
    }

    private static func draftActions(
        for message: ChatMessage, in snapshot: ChatSnapshot, screen: ChatActionScreen
    ) -> [ChatAction] {
        let hostControl = snapshot.messageActions.useAsDraft
        guard message.role == .user, hostControl.isOffered else { return [] }

        let conflict: String?
        switch snapshot.footer {
        case .readOnly: return []
        case .request: conflict = ChatWaitingMessage.answerFirstReason
        case .composer(let composer):
            conflict = ChatWaitingMessage.editConflict(composer: composer, hasQuote: screen.hasQuote)
        }

        let control = conflict.map { ChatControl.disabled(reason: $0) } ?? hostControl
        let confirmation = screen.draftHasWords
            ? ChatActionConfirmation(message: "The prompt will be added after a blank line.") : nil
        return [.init(.useAsDraft, control: control, confirmation: confirmation)]
    }

    private static func waitingActions(
        for message: ChatWaitingMessage, footer: ChatFooter, screen: ChatActionScreen
    ) -> [ChatAction] {
        let composer: ChatComposerState?
        switch footer {
        case .readOnly: return [.init(.copyText)]
        case .request: composer = nil
        case .composer(let state): composer = state
        }

        let held = message.holding(
            requestPending: composer == nil,
            editConflict: ChatWaitingMessage.editConflict(composer: composer, hasQuote: screen.hasQuote)
        )
        let confirmation = screen.draftHasWords
            ? ChatActionConfirmation(message: "Sending it again puts it last.") : nil
        return [
            .init(.copyText),
            .init(.steer, control: held.steer),
            .init(.edit, control: held.edit, confirmation: confirmation),
            .init(.remove, control: held.remove),
        ].filter { $0.control.isOffered }
    }
}

package extension ChatSnapshot {
    /// The turn prompt or message entry that a message or code action targets.
    func actionMessage(id: String) -> ChatMessage? {
        for turn in turns {
            if let prompt = turn.prompt, prompt.id == id { return prompt }
            for entry in turn.entries {
                if case .message(let message) = entry, message.id == id { return message }
            }
        }
        return nil
    }

    /// The first tool with this ID, in an activity group or a nested event.
    func actionTool(id: String) -> ChatTool? {
        for turn in turns {
            for entry in turn.entries {
                switch entry {
                case .activity(let group):
                    if let tool = group.tools.first(where: { $0.id == id }) { return tool }
                case .event(let event):
                    if let tool = event.actionTool(id: id) { return tool }
                default: break
                }
            }
        }
        return nil
    }
}

private extension ChatAgentEvent {
    func actionTool(id: String) -> ChatTool? {
        if case .tool(let tool) = content, tool.id == id { return tool }
        return children.lazy.compactMap { $0.actionTool(id: id) }.first
    }
}
