import ChatCore
import SwiftUI

/// The context menu and named assistive actions on a SwiftUI row share the
/// same list. Attach assistive actions directly to the primary focus stop.
struct ChatRowActionPresenter: ViewModifier {
    let target: ChatActionTarget?
    var showsToolDetails = false
    var toggleDetails: (() -> Void)?
    var contextMenu = false
    var accessibility = true

    @Environment(\.chatActionContext) private var context

    func body(content: Content) -> some View {
        if let context, let target {
            let actions = context.router.actions(for: target, showsToolDetails: showsToolDetails)
            let perform: (ChatAction.Kind) -> Void = { kind in
                context.router.perform(kind, on: target, scope: context.scope, toggleDetails: toggleDetails)
            }
            let leaf = content.accessibilityActions {
                if accessibility {
                    ForEach(ChatActionRouter.accessibilityActions(in: actions)) { action in
                        Button(action.title) { perform(action.kind) }
                    }
                }
            }
            if contextMenu, !actions.isEmpty {
                leaf.contextMenu {
                    ForEach(actions.filter { !$0.isDestructive }) { action in
                        menuButton(action, perform: perform)
                    }
                    let destructive = actions.filter(\.isDestructive)
                    if !destructive.isEmpty {
                        Divider()
                        ForEach(destructive) { action in
                            menuButton(action, perform: perform)
                        }
                    }
                }
            } else {
                leaf
            }
        } else {
            content
        }
    }

    private func menuButton(_ action: ChatAction, perform: @escaping (ChatAction.Kind) -> Void) -> some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            perform(action.kind)
        } label: {
            Label(action.title, systemImage: action.symbolName)
            if let reason = action.control.disabledReason { Text(reason) }
        }
        .disabled(!action.control.isEnabled)
        .accessibilityHint(action.control.disabledReason ?? "")
    }
}

struct ChatReplyCopyButton: View {
    let message: ChatMessage
    let isVisible: Bool

    @Environment(\.chatActionContext) private var context
    @State private var copiedText: String?
    @State private var clearFeedback: Task<Void, Never>?

    private var copied: Bool { copiedText?.utf8.elementsEqual(message.text.utf8) == true }

    var body: some View {
        Button {
            guard let context,
                  case .some(.copied(let text)) = context.router.perform(
                      .copyMessage, on: .message(id: message.id), scope: context.scope, fromReplyBar: true
                  ) else { return }
            copiedText = text
            clearFeedback?.cancel()
            clearFeedback = Task {
                do { try await Task.sleep(for: .seconds(1.5)) }
                catch { return }
                copiedText = nil
            }
        } label: {
            ZStack(alignment: .leading) {
                Label("Copy", systemImage: "doc.on.doc").opacity(copied ? 0 : 1)
                Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0)
            }
            .chatFont(.caption)
            .padding(.horizontal, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy message")
        .accessibilityIdentifier("conversation.reply.copy")
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .disabled(!isVisible)
        .accessibilityHidden(!isVisible)
    }
}
