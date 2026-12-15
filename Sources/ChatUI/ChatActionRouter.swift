import ChatCore
import SwiftUI

/// A menu may outlive the view that offered it. Resolve its choice against
/// this conversation's latest snapshot before touching the pasteboard or host.
@MainActor
final class ChatActionRouter {
    enum Result: Equatable {
        case copied(String)
        case performed
        case awaitingConfirmation
    }

    struct Selection: Equatable {
        let kind: ChatAction.Kind
        let target: ChatActionTarget
        let scope: UUID
    }

    private let copy: (String) -> Void
    private var snapshot: ChatSnapshot?
    private var screen = ChatActionScreen()
    private var onIntent: (ChatIntent) -> Void = { _ in }
    private var onConfirmation: (Selection, ChatActionConfirmation) -> Void = { _, _ in }
    private(set) var scope = UUID()

    init(copy: @escaping (String) -> Void = ChatPasteboard.copy) {
        self.copy = copy
    }

    func update(
        snapshot: ChatSnapshot, screen: ChatActionScreen,
        onIntent: @escaping (ChatIntent) -> Void,
        onConfirmation: @escaping (Selection, ChatActionConfirmation) -> Void = { _, _ in }
    ) {
        if let previous = self.snapshot,
           previous.conversationID != snapshot.conversationID
            || previous.actionsReadOnly != snapshot.actionsReadOnly
            || (previous.phase == .unavailable) != (snapshot.phase == .unavailable) {
            scope = UUID()
        }
        self.snapshot = snapshot
        self.screen = screen
        self.onIntent = onIntent
        self.onConfirmation = onConfirmation
    }

    func actions(for target: ChatActionTarget, showsToolDetails: Bool = false) -> [ChatAction] {
        guard let snapshot, snapshot.phase != .unavailable else { return [] }
        var state = screen
        state.showsToolDetails = showsToolDetails
        return ChatActionMenu.actions(for: target, in: snapshot, screen: state).filter { action in
            action.kind != .steer || snapshot.turnControls.turnID != nil
        }
    }

    static func accessibilityActions(in list: [ChatAction]) -> [ChatAction] {
        list.filter(\.control.isEnabled)
    }

    @discardableResult
    func perform(
        _ kind: ChatAction.Kind, on target: ChatActionTarget, scope: UUID,
        toggleDetails: (() -> Void)? = nil, fromReplyBar: Bool = false
    ) -> Result? {
        let selection = Selection(kind: kind, target: target, scope: scope)
        guard let snapshot, let action = enabledAction(for: selection) else { return nil }

        if fromReplyBar {
            guard snapshot.phase != .working, let newest = snapshot.newestActionReplyID,
                  target == .message(id: newest) else { return nil }
        }

        if let confirmation = action.confirmation {
            onConfirmation(selection, confirmation)
            return .awaitingConfirmation
        }

        let text: String
        switch (kind, target) {
        case (.copyMessage, .message(let id)), (.copyMessage, .code(let id, _)):
            guard let message = snapshot.messageForAction(id) else { return nil }
            text = message.text
        case (.copyCode, .code(let id, let line)):
            guard let message = snapshot.messageForAction(id),
                  let block = ChatMarkdown.sourcedBlocks(from: message.text).first(where: {
                      $0.lines.lowerBound == line
                  }), case .code(_, let code) = block.block else { return nil }
            text = code
        case (.copyText, .waiting(let id)):
            guard let message = snapshot.waiting.first(where: { $0.id == id }) else { return nil }
            text = message.text
        case (.copyText, .tool(let id)):
            guard let tool = snapshot.toolForAction(id) else { return nil }
            text = tool.summary
        case (.showDetails, .tool):
            guard let toggleDetails else { return nil }
            toggleDetails()
            return .performed
        case (.steer, .waiting(let id)):
            guard let turnID = snapshot.turnControls.turnID else { return nil }
            onIntent(.steerWaiting(messageID: id, turnID: turnID))
            return .performed
        case (.edit, .waiting), (.useAsDraft, .message):
            return emitDraftIntent(for: selection)
        case (.remove, .waiting(let id)):
            onIntent(.removeWaiting(messageID: id))
            return .performed
        default:
            return nil
        }
        copy(text)
        return .copied(text)
    }

    func enabledAction(for selection: Selection) -> ChatAction? {
        guard selection.scope == scope else { return nil }
        return actions(for: selection.target).first { $0.kind == selection.kind && $0.control.isEnabled }
    }

    func confirm(_ selection: Selection) {
        guard enabledAction(for: selection) != nil else { return }
        _ = emitDraftIntent(for: selection)
    }

    private func emitDraftIntent(for selection: Selection) -> Result? {
        switch (selection.kind, selection.target) {
        case (.edit, .waiting(let id)):
            onIntent(.editWaiting(messageID: id))
        case (.useAsDraft, .message(let id)):
            guard let message = snapshot?.messageForAction(id) else { return nil }
            onIntent(.useAsDraft(messageID: id, text: message.text))
        default:
            return nil
        }
        return .performed
    }
}

extension ChatSnapshot {
    fileprivate var actionsReadOnly: Bool {
        if case .readOnly = input { return true }
        return false
    }

    var newestActionReplyID: String? {
        guard !paging.hasNewer else { return nil }
        for turn in turns.reversed() {
            for entry in turn.entries.reversed() {
                if case .message(let message) = entry, message.role == .assistant, message.envelope == nil {
                    return message.id
                }
            }
        }
        return nil
    }

    fileprivate func messageForAction(_ id: String) -> ChatMessage? {
        for turn in turns {
            if let prompt = turn.prompt, prompt.id == id { return prompt }
            for entry in turn.entries {
                if case .message(let message) = entry, message.id == id { return message }
            }
        }
        return nil
    }

    fileprivate func toolForAction(_ id: String) -> ChatTool? {
        for turn in turns {
            for entry in turn.entries {
                switch entry {
                case .activity(let group):
                    if let tool = group.tools.first(where: { $0.id == id }) { return tool }
                case .event(let event):
                    if let tool = event.toolForAction(id) { return tool }
                default: break
                }
            }
        }
        return nil
    }
}

private extension ChatAgentEvent {
    func toolForAction(_ id: String) -> ChatTool? {
        if case .tool(let tool) = content, tool.id == id { return tool }
        return children.lazy.compactMap { $0.toolForAction(id) }.first
    }
}

struct ChatActionContext: Equatable {
    let router: ChatActionRouter
    let scope: UUID

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.router === rhs.router && lhs.scope == rhs.scope
    }
}

private struct ChatActionContextKey: EnvironmentKey {
    static var defaultValue: ChatActionContext? { nil }
}

private struct ChatActionTargetKey: EnvironmentKey {
    static var defaultValue: ChatActionTarget? { nil }
}

extension EnvironmentValues {
    var chatActionContext: ChatActionContext? {
        get { self[ChatActionContextKey.self] }
        set { self[ChatActionContextKey.self] = newValue }
    }

    var chatActionTarget: ChatActionTarget? {
        get { self[ChatActionTargetKey.self] }
        set { self[ChatActionTargetKey.self] = newValue }
    }
}
