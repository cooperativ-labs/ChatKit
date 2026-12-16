import ChatCore
import Foundation

/// Lets a harness stop at a named point until a UI test taps Continue.
@MainActor
final class HarnessGate {
    private var continuation: CheckedContinuation<Void, Never>?

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    func wait() async {
        await withCheckedContinuation { continuation = $0 }
    }
}

/// The last fenced code block in `text`, as `ChatMarkdown` parses it, or nil
/// when there is none.
func lastCodeBlock(in text: String) -> String? {
    ChatMarkdown.blocks(from: text).reversed().lazy.compactMap { block -> String? in
        if case .code(_, let code) = block { return code }
        return nil
    }.first
}

/// A working conversation with one prompt turn and the given assistant rows,
/// the shape both harnesses show.
func harnessSnapshot(
    conversationID: String,
    promptID: String,
    prompt: String,
    replies: [(id: String, text: String)]
) -> ChatSnapshot {
    ChatSnapshot(
        conversationID: conversationID,
        phase: .working,
        turns: [ChatTurn(
            id: promptID,
            prompt: ChatMessage(id: promptID, role: .user, text: prompt),
            entries: replies.map { .message(ChatMessage(id: $0.id, role: .assistant, text: $0.text)) },
            isNewest: true
        )],
        paging: ChatPaging(tailID: replies.last?.id ?? promptID),
        input: .composer(ChatComposerState(placeholder: "Message the agent"))
    )
}

/// Gives a finished harness a moment to flush its output, then quits.
@MainActor
func exitHarness() async -> Never {
    try? await Task.sleep(for: .milliseconds(300))
    exit(0)
}
