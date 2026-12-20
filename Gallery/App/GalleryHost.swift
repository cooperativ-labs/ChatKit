import ChatCore
import Foundation
import Observation

enum GalleryScenario: String, CaseIterable {
    /// A short conversation and a full composer.
    case idle
    /// Enough rows to scroll, with earlier ones to load.
    case long
    /// The agent is busy and the host holds messages.
    case working
    case activity
    case activityLong
    /// The host cannot hold a message, so it waits on this device.
    case waitingHere
    /// Two staged files and no text.
    case files
    case question
    case form
    /// A form the host app could not express.
    case unsupportedForm
    case readOnly
    /// A send nobody confirmed.
    case unconfirmed
    /// A host that offers nothing beyond sending text.
    case minimal
    /// Replies that can be quoted into the next message.
    case quoting
    /// One message waits on the host.
    case queueOne
    /// More than fit, with a failed change and two of the same words.
    case queueMany
    /// A draft steered into the turn and not yet confirmed.
    case steering
    /// The host holds steering for now.
    case steerHeld
    /// A request has the composer's place while messages wait.
    case queueRequest
    case messageActions
    case useAsDraft
    case messageActionsReadOnly
    case messageActionsFailedSend
    /// A model chip, a context meter and the remaining facts.
    case sessionFacts
}

/// The smallest host app that keeps ChatKit's promises: it re-checks each
/// intent against the state as it is now, and clears the draft only when it
/// takes the message.
@MainActor
@Observable
final class GalleryHost {
    /// What can happen without the person touching the conversation.
    enum Event: String, CaseIterable {
        case correctActivity
        case append, stream, growLater, ask, askNext, settle, refuse, startTurn, finishTurn, switchChat, loseAccess
        /// The newest change to the next waiting message did not happen.
        case failChange
        /// The host sends the next waiting message ten seconds from now.
        case flushLater
    }

    enum DraftConflict: String {
        case files, quote, dictating, request
    }

    var draft = ""
    /// Kept apart from the draft, and cleared with it.
    var quote: ChatQuote?
    /// Every intent, in the order it arrived, in a few words.
    private(set) var log: [String] = []
    private(set) var snapshot: ChatSnapshot
    private var count = 0

    init(_ scenario: GalleryScenario, draft: String = "", draftConflict: DraftConflict? = nil) {
        snapshot = Self.snapshot(scenario)
        self.draft = draft
        switch draftConflict {
        case .files:
            composer?.attachments.items = [.init(id: "log", name: "build.log", kind: .file)]
        case .quote:
            quote = ChatQuote(conversationID: snapshot.conversationID, messageID: "action-reply", text: "Newest reply")
        case .dictating:
            composer?.recording.phase = .listening
        case .request:
            happen(.ask)
        case nil:
            break
        }
    }

    func togglePhaseForActionCheck() {
        snapshot.phase = snapshot.phase == .working ? .idle : .working
    }

    func disableDraftReuse() {
        snapshot.messageActions.useAsDraft = .absent
    }

    // MARK: - Intents

    func handle(_ intent: ChatIntent) {
        log.append(Self.words(intent))
        switch intent {
        case .send(let message):
            guard composer?.submit.mode == .send, quoteMaySend(message), take(message) else { return }
            // The one plain body, as the agent and the transcript see it.
            append(.message(ChatMessage(id: next("sent"), role: .user, text: message.body)))
        case .queue(let message):
            guard message.quote == nil, composer?.submit.mode.queues == true, take(message) else { return }
            snapshot.waiting.append(ChatWaitingMessage(
                id: next("waiting"), text: message.text, steer: .enabled, location: .host
            ))
        case .steer(let message, let turnID):
            guard message.quote == nil, turnID == snapshot.turnControls.turnID, take(message) else { return }
            append(.message(ChatMessage(id: next("steered"), role: .user, text: message.text)))
        case .editWaiting(let id):
            guard let message = snapshot.waiting.first(where: { $0.id == id }) else { return }
            snapshot.waiting.removeAll { $0.id == id }
            draft = draft.isEmpty ? message.text : draft + "\n\n" + message.text
        case .useAsDraft(let id, let text):
            let actions = ChatActionMenu.actions(
                for: .message(id: id), in: snapshot, screen: .init(hasQuote: quote != nil)
            )
            guard actions.contains(where: { $0.kind == .useAsDraft && $0.control.isEnabled }),
                  let prompt = snapshot.turns.compactMap(\.prompt).first(where: { $0.id == id }),
                  prompt.text.utf8.elementsEqual(text.utf8) else { return }
            draft = ChatDraft.appending(text, to: draft)
        case .removeWaiting(let id), .steerWaiting(let id, _):
            snapshot.waiting.removeAll { $0.id == id }
        case .cancelTurn:
            happen(.finishTurn)
        case .answer(let answer):
            update(answer.requestID) { $0.answer = ChatAnswerStatus(choice: "your answer", outcome: .submitting) }
        case .removeFile(let id):
            composer?.attachments.items.removeAll { $0.id == id }
        case .recording(.start):
            composer?.recording.phase = .listening
        case .recording(.finish):
            composer?.recording.phase = .idle
            draft += draft.isEmpty ? "dictated" : " dictated"
        case .recording(.discard):
            composer?.recording.phase = .idle
        case .loadOlder:
            loadOlder()
        case .resolveOperation(let id, let action):
            guard let operation = snapshot.operations.first(where: { $0.id == id }) else { return }
            snapshot.operations.removeAll { $0.id == id }
            if action == .sendAgain {
                append(.message(ChatMessage(id: next("sent"), role: .user, text: operation.text)))
            }
        case .loadNewer, .jumpToLatest, .pickFiles, .hostAction:
            break
        @unknown default:
            break
        }
    }

    /// The same check the composer made, made again with what is true now.
    private func quoteMaySend(_ message: ChatOutgoingMessage) -> Bool {
        guard let quote = message.quote else { return true }
        guard let composer, quote.conversationID == snapshot.conversationID else { return false }
        return composer.quoting.sendingProblem(
            question: message.text, quote: quote,
            stagedFileCount: message.fileIDs.count, mode: composer.submit.mode
        ) == nil
    }

    private func take(_ message: ChatOutgoingMessage) -> Bool {
        guard message.text == draft, message.quote == quote,
              message.fileIDs == composer?.attachments.items.map(\.id) else { return false }
        draft = ""
        quote = nil
        composer?.attachments.items = []
        return true
    }

    /// Line breaks and tabs written out, so one line shows the exact body.
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    private static func words(_ intent: ChatIntent) -> String {
        switch intent {
        case .send(let message) where message.quote != nil:
            "send(\(escaped(message.body));\(message.fileIDs.joined(separator: ",")))"
        case .send(let message): "send(\(message.text);\(message.fileIDs.joined(separator: ",")))"
        case .queue(let message): "queue(\(message.text);\(message.fileIDs.joined(separator: ",")))"
        case .steer(let message, let turn): "steer(\(message.text);\(turn))"
        case .useAsDraft(let id, let text): "useAsDraft(\(id);\(escaped(text)))"
        case .answer(let answer): "answer(\(answer.requestID);\(answer.content))"
        case .resolveOperation(let id, .copyText): "resolveOperation(\(id);copyText)"
        default: "\(intent)"
        }
    }

    // MARK: - The host's side

    func happen(_ event: Event) {
        switch event {
        case .correctActivity:
            guard let turn = snapshot.turns.indices.last,
                  let index = snapshot.turns[turn].entries.firstIndex(where: { $0.id == "activity-head" }),
                  case .activity(var group) = snapshot.turns[turn].entries[index],
                  let failed = group.tools.firstIndex(where: { $0.status == .failed }) else { return }
            group.tools[failed].status = .succeeded
            snapshot.turns[turn].entries[index] = .activity(group)
        case .append:
            append(.message(ChatMessage(id: next("reply"), role: .assistant, text: "Reply \(count)\n\nwith a second line.")))
        case .stream:
            stream()
        case .growLater:
            // A token lands in the newest reply's last block while the reader
            // is looking at it.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                grow()
            }
        case .ask:
            ask(Self.request("first"))
        case .askNext:
            settlePending()
            ask(Self.request("second"))
        case .settle:
            settlePending()
        case .refuse:
            guard let id = snapshot.pendingRequest?.requestID else { return }
            update(id) { $0.answer = ChatAnswerStatus(choice: "your answer", outcome: .refused("The host said no.")) }
        case .startTurn:
            snapshot.phase = .working
            snapshot.turnControls = ChatTurnControls(turnID: next("turn"), cancel: .enabled, steer: .enabled)
            composer?.submit = ChatSubmitControl(mode: .queueOnHost)
        case .finishTurn:
            snapshot.phase = .idle
            snapshot.turnControls = ChatTurnControls()
            composer?.submit = ChatSubmitControl()
        case .failChange:
            guard !snapshot.waiting.isEmpty else { return }
            snapshot.waiting[0].failure = "The host did not remove it."
        case .flushLater:
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if !snapshot.waiting.isEmpty { snapshot.waiting.removeFirst() }
            }
        case .switchChat:
            // The quote is left for ChatKit to drop: it belongs to the old
            // conversation, and must not reach the new one either way.
            snapshot = Self.snapshot(.idle, id: next("chat"))
            draft = ""
        case .loseAccess:
            snapshot = .accessLost(conversationID: snapshot.conversationID, reason: ChatNotice(
                id: "lost", kind: .readOnly, title: "You no longer have access to this conversation."
            ))
            draft = ""
            quote = nil
        }
    }

    /// The newest reply grows in place, as a streamed one does.
    private func stream() {
        guard let turn = snapshot.turns.indices.last,
              case .message(let message) = snapshot.turns[turn].entries.last, message.role == .assistant
        else { return append(.message(ChatMessage(id: next("reply"), role: .assistant, text: "Streaming"))) }
        let text = message.text + "\n\n" + (1...6).map { "Streamed line \($0)" }.joined(separator: "\n") + "\n\nStreamed end"
        let last = snapshot.turns[turn].entries.indices.last!
        snapshot.turns[turn].entries[last] = .message(ChatMessage(id: message.id, role: .assistant, text: text))
    }

    private func grow() {
        guard let turn = snapshot.turns.indices.last,
              case .message(let message) = snapshot.turns[turn].entries.last, message.role == .assistant
        else { return }
        let last = snapshot.turns[turn].entries.indices.last!
        snapshot.turns[turn].entries[last] = .message(ChatMessage(id: message.id, role: .assistant, text: message.text + " more"))
    }

    private func ask(_ request: ChatRequest) {
        snapshot.phase = .awaitingAnswer
        // A recording belongs to the composer the request replaces: it ends
        // and its text still lands in the draft.
        if composer?.recording.phase == .listening {
            composer?.recording.phase = .idle
            draft += draft.isEmpty ? "dictated" : " dictated"
        }
        append(.request(request))
    }

    private func settlePending() {
        guard let id = snapshot.pendingRequest?.requestID else { return }
        snapshot.phase = .idle
        update(id) {
            $0.isAwaitingAnswer = false
            $0.outcome = "Answered at the terminal"
        }
    }

    private func loadOlder() {
        let anchor = snapshot.turns.first?.entries.first?.id ?? snapshot.turns.first?.id
        let older = (0..<8).map { Self.turn("older\($0)", prompt: "Older question \($0)", reply: "Older reply \($0)") }
        snapshot.turns.insert(contentsOf: older, at: 0)
        snapshot.paging.earlier = .none
        snapshot.paging.prependAnchorID = anchor
    }

    private var composer: ChatComposerState? {
        get {
            guard case .composer(let composer) = snapshot.input else { return nil }
            return composer
        }
        set { if let newValue { snapshot.input = .composer(newValue) } }
    }

    private func append(_ entry: ChatEntry) {
        if case .message(let message) = entry, message.role == .user {
            snapshot.turns.append(ChatTurn(id: message.id, prompt: message))
        } else if snapshot.turns.isEmpty {
            snapshot.turns = [ChatTurn(id: "window", entries: [entry])]
        } else {
            snapshot.turns[snapshot.turns.count - 1].entries.append(entry)
        }
        snapshot.paging.tailID = entry.id
    }

    private func update(_ requestID: String, _ change: (inout ChatRequest) -> Void) {
        for turn in snapshot.turns.indices {
            for entry in snapshot.turns[turn].entries.indices {
                guard case .request(var request) = snapshot.turns[turn].entries[entry], request.requestID == requestID
                else { continue }
                change(&request)
                snapshot.turns[turn].entries[entry] = .request(request)
            }
        }
    }

    private func next(_ prefix: String) -> String {
        count += 1
        return "\(prefix)-\(count)"
    }

    // MARK: - Scenarios

    private static func turn(_ id: String, prompt: String, reply: String) -> ChatTurn {
        ChatTurn(id: id, prompt: ChatMessage(id: id, role: .user, text: prompt), entries: [
            .message(ChatMessage(id: id + "-reply", role: .assistant, text: reply)),
        ])
    }

    private static func request(_ id: String) -> ChatRequest {
        ChatRequest(
            id: "row-" + id, requestID: id, kind: .command, prompt: "May I run the \(id) command?",
            details: [ChatRequestDetail(id: "command", content: .code("swift test --filter \(id)"))],
            isAwaitingAnswer: true, answering: .enabled,
            options: [
                ChatRequestOption(id: "allow", label: "Allow once"),
                ChatRequestOption(id: "deny", label: "Deny with feedback", needs: .text),
            ]
        )
    }

    private static func snapshot(_ scenario: GalleryScenario, id: String = "gallery") -> ChatSnapshot {
        var composer = ChatComposerState(
            placeholder: "Message the agent",
            commands: [ChatCommand(name: "compact", description: "Compact the conversation", source: "builtin")],
            useCommands: .enabled,
            attachments: ChatAttachmentTray(sources: [.photoLibrary, .files], picking: .enabled, pasting: .enabled),
            recording: ChatRecordingState(phase: .idle, level: 0.5),
            menu: [ChatHostAction(id: "terminal", title: "Open terminal", symbolName: "terminal")]
        )
        var snapshot = ChatSnapshot(conversationID: id, phase: .idle, turns: [
            ChatTurn(
                id: "u1", prompt: ChatMessage(id: "u1", role: .user, text: "Does the **build** pass?"),
                entries: [
                    .activity(ChatActivityGroup(id: "t1", tools: [
                        ChatTool(id: "t1", name: "Bash", summary: "swift build", status: .succeeded),
                        ChatTool(id: "t2", name: "Read", summary: "Package.swift", status: .failed),
                    ])),
                    .message(ChatMessage(id: "a1", role: .assistant, text: reply)),
                ],
                isNewest: true
            ),
        ], paging: ChatPaging(tailID: "a1"), input: .composer(composer))

        func busy(_ mode: ChatSubmitControl.Mode) {
            snapshot.phase = .working
            snapshot.turnControls = ChatTurnControls(turnID: "turn-1", cancel: .enabled, steer: .enabled)
            composer.submit = ChatSubmitControl(
                mode: mode,
                files: mode == .queueOnDevice ? .disabled(reason: "Files can be sent once the agent is ready.") : .enabled
            )
            composer.useCommands = .disabled(reason: "Slash commands need an idle turn.")
        }
        func pending(_ request: ChatRequest) {
            snapshot.phase = .awaitingAnswer
            snapshot.turns[0].entries.append(.request(request))
            snapshot.paging.tailID = request.id
        }
        let files = [
            ChatAttachmentPreview(id: "image", name: "screenshot.png", kind: .image),
            ChatAttachmentPreview(id: "file", name: "crash-report.txt", kind: .file),
        ]

        func waiting(
            _ id: String, _ text: String, steer: ChatControl = .enabled, failure: String? = nil
        ) -> ChatWaitingMessage {
            ChatWaitingMessage(id: id, text: text, steer: steer, failure: failure, location: .host)
        }
        let first = waiting("first", "Run the tests next")

        switch scenario {
        case .idle:
            break
        case .queueOne:
            busy(.queueOnHost)
            snapshot.waiting = [first]
        case .queueMany:
            busy(.queueOnHost)
            snapshot.waiting = [
                first,
                waiting("second", "Summarize failures", steer: .absent),
                waiting("third", "Run the tests next", failure: "The host did not remove it."),
                waiting("fourth", "Then update the changelog with everything that changed since the last release"),
            ]
        case .steering:
            busy(.queueOnHost)
            snapshot.waiting = [first]
            snapshot.pendingSteers = [ChatPendingSteer(id: "steer-op")]
        case .steerHeld:
            busy(.queueOnHost)
            snapshot.turnControls.steer = .disabled(reason: "Checking access.")
            snapshot.waiting = [waiting("first", "Run the tests next", steer: .disabled(reason: "Checking access."))]
        case .queueRequest:
            busy(.queueOnHost)
            snapshot.waiting = [first, waiting("second", "Summarize failures")]
            pending(Self.request("first"))
        case .long:
            snapshot.turns = (1...12).map { turn("turn\($0)", prompt: "Question \($0)", reply: "Reply to \($0)\n\n" + reply) }
            snapshot.turns[11].isNewest = true
            snapshot.paging = ChatPaging(earlier: .onHost, tailID: "turn12-reply")
        case .working:
            busy(.queueOnHost)
        case .activity, .activityLong:
            busy(.queueOnHost)
            let tools = scenario == .activity ? [
                ChatTool(id: "activity-head", name: "Bash", summary: "Running command detail", status: .running),
                ChatTool(id: "activity-failed", name: "Read", summary: "Failed call detail", status: .failed),
            ] : (1...35).map {
                ChatTool(id: "activity-\($0)", name: "Read", summary: "Call \($0) detail", status: $0 == 35 ? .failed : .succeeded)
            }
            snapshot.turns = [ChatTurn(id: "activity-turn", entries: [
                .activity(ChatActivityGroup(id: tools[0].id, tools: tools)),
                .message(ChatMessage(id: "activity-prose", role: .assistant, text: "The answer stays in the transcript.")),
            ], isNewest: true)]
            snapshot.paging = ChatPaging(tailID: "activity-prose")
        case .waitingHere:
            busy(.queueOnDevice)
            snapshot.turnControls.steer = .absent
            composer.attachments.items = files
        case .files:
            composer.attachments.items = files
        case .question:
            pending(ChatRequest(
                id: "row-question", requestID: "question", kind: .question, prompt: "Which color?",
                isAwaitingAnswer: true, answering: .enabled,
                questions: [ChatQuestion(id: "color", header: "Theme", text: "Which color?", options: [
                    .init(label: "Red", description: "Loud"), .init(label: "Blue", description: "Calm"),
                ])]
            ))
        case .form, .unsupportedForm:
            pending(ChatRequest(
                id: "row-form", requestID: "form", kind: .form, prompt: "Fill in the release details.",
                isAwaitingAnswer: true, answering: .enabled,
                fallback: scenario == .form ? nil : "Complete this form at the terminal.",
                options: [
                    ChatRequestOption(id: "submit", label: "Submit", needs: .form),
                    ChatRequestOption(id: "decline", label: "Decline"),
                ],
                form: scenario == .form ? ChatForm(fields: [
                    ChatFormField(id: "version", label: "Version", help: "Such as 1.0.1", kind: .text, isRequired: true),
                    ChatFormField(id: "count", label: "Build number", kind: .integer, minimum: 1),
                    ChatFormField(id: "beta", label: "Beta", kind: .boolean, defaultValue: .boolean(false)),
                ]) : nil
            ))
        case .readOnly:
            snapshot.input = .readOnly(ChatNotice(id: "view", kind: .readOnly, title: "This phone can only watch."))
            return snapshot
        case .messageActions, .messageActionsReadOnly, .useAsDraft:
            snapshot.turns = [
                turn("older", prompt: "Earlier prompt", reply: "Earlier reply"),
                ChatTurn(
                    id: "action-prompt", prompt: ChatMessage(id: "action-prompt", role: .user, text: "Copy the **original** prompt."),
                    entries: [
                        .activity(ChatActivityGroup(id: "action-tool", tools: [
                            ChatTool(id: "action-tool", name: "Bash", summary: "swift test --filter Copy", status: .succeeded),
                        ])),
                        .message(ChatMessage(id: "action-reply", role: .assistant, text: "Newest **reply**.\n\n```swift\n    let answer = 42\n```")),
                    ],
                    isNewest: true
                ),
            ]
            snapshot.paging = ChatPaging(tailID: "action-reply")
            composer.quoting = ChatQuoting(control: .enabled)
            if scenario != .messageActions {
                snapshot.messageActions.useAsDraft = .enabled
            }
            if scenario == .useAsDraft {
                snapshot.turns[0].entries.append(.message(ChatMessage(
                    id: "action-command", role: .user, text: "<bash-input>pwd</bash-input><bash-stdout>/work</bash-stdout>"
                )))
            }
            if scenario == .messageActionsReadOnly {
                snapshot.waiting = [first]
                snapshot.input = .readOnly(ChatNotice(id: "view", kind: .readOnly, title: "This phone can only watch."))
                return snapshot
            }
        case .messageActionsFailedSend:
            snapshot.operations = [ChatOperation(
                id: "failed-copy", text: "Failed send: exact **text**.", kind: .refused, title: "Message refused",
                detail: "The agent did not accept the message.", actions: [.copyText]
            )]
        case .unconfirmed:
            snapshot.operations = [ChatOperation(
                id: "op", text: "Did this arrive?", kind: .uncertain, title: "Not confirmed",
                detail: "The connection dropped before the host answered.", actions: [.sendAgain, .dismiss]
            )]
        case .minimal:
            composer = ChatComposerState()
        case .sessionFacts:
            snapshot.modelName = "Haiku 5.5"
            snapshot.contextUsage = ChatContextUsage(percent: 62)
            snapshot.sessionFacts = "medium effort · Plan mode"
        case .quoting:
            snapshot.turns = (1...6).map { turn("turn\($0)", prompt: "Question \($0)", reply: "Reply to \($0)\n\n" + reply) }
            snapshot.turns.append(ChatTurn(
                id: "q", prompt: ChatMessage(id: "q", role: .user, text: "Explain the **build** step"),
                entries: [
                    .activity(ChatActivityGroup(id: "qt", tools: [
                        ChatTool(id: "qt1", name: "Bash", summary: "SENTINEL-TOOL swift build", status: .succeeded),
                    ])),
                    .message(ChatMessage(id: "qa", role: .assistant, text: quotable)),
                ],
                isNewest: true
            ))
            snapshot.paging = ChatPaging(tailID: "qa")
            composer.quoting = ChatQuoting(control: .enabled, messageByteLimit: 16 * 1024)
        }
        snapshot.input = .composer(composer)
        return snapshot
    }

    private static let quotable = """
    Results look good 🚀, see the [guide](https://example.com/SENTINEL-URL).

    ```swift
    if ready {
        let count = 2
    }
    ```

    - First item
    - Second item
    """

    private static let reply = """
    ## Result

    It passes. Run `swift test` **first**, then:

    1. Open the project.
    2. Build it.

    ```swift
    let package = Package(name: "ChatKit", platforms: [.iOS(.v17), .macOS(.v14)])
    ```
    """
}
