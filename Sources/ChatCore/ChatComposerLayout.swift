import Foundation

/// Which controls the composer's footer row shows, and whether its primary
/// button would send, queue or wait.
///
/// The footer reads `[+] … [mic] [steer] [send/queue] [stop]`. These rules
/// are the ones the composer has always applied; they live here so the view
/// and the tests read the same answer:
///
/// - A file alone is a message: text is not required beside it.
/// - While the host cannot take a message the button queues it instead, but
///   files never wait on this device, so with any staged the button stays a
///   Queue button and is off until they are removed or Send comes back. The
///   host may hold files in its own queue when it says it can.
/// - A slash command needs an idle turn (`canUseSlashCommands`); it is never
///   sent, queued or steered otherwise.
/// - Stop takes Send's place while the draft is empty, and Send comes back
///   beside it once there is something to send. Stop never depends on the
///   draft or the waiting messages.
/// - Steer sends text into the running turn the host names. It is only drawn
///   beside Queue, never with files or a quote, and stays drawn, off with a
///   reason, while something holds it for now.
/// - The mic shows whenever this build offers dictation, including after a
///   failed attempt, when it reads as unavailable and a tap tries again.
/// - While dictation is listening the record bar replaces the footer, so
///   Send/Queue and Stop are hidden with it. They keep their slots
///   (`showsSend`, `showsStop`) so the mic does not move under a finger that
///   is holding it to talk.
/// - From the moment dictation starts until its text has landed in the draft,
///   nothing is sent: the draft is about to change.
/// - A question with a quote is only ever sent directly: it is not queued,
///   not steered, and not sent beside files or as a slash command. A quote
///   alone is not a message. `quoteProblem` says why it cannot go.
///
/// Nothing here makes an action possible that the host did not offer. Every
/// intent still goes to the host app, which checks again before acting.
public struct ChatComposerLayout: Equatable, Sendable {
    /// What the primary button is for, whether or not it can be pressed now.
    public enum PrimaryAction: Equatable, Sendable {
        /// Start a new turn now.
        case send
        /// Wait for the next available turn, in order, at this location.
        case queue(ChatWaitingMessage.Location)

        public var queues: Bool { self != .send }
    }

    /// Said beside the buttons when Queue and Steer are both drawn.
    public static let queueOrSteerHint = "Queue waits for the next turn. Steer updates this one."
    /// Said beside a Queue button that has no Steer to compare with.
    public static let queueHint = "Queue waits for the next turn."
    /// Why a Queue button is off while files are staged and the message could
    /// only wait on this device.
    public static let filesCannotWaitReason = "Files can't wait on this device. Remove them, or wait until you can send."

    /// There is text, or at least one staged file.
    public let hasContent: Bool
    /// A tap on the primary button would queue the message rather than send
    /// it now. False while the button is off; `primaryAction` still says
    /// what it is for.
    public let queues: Bool
    /// The primary button would do something if pressed.
    public let canSubmit: Bool
    /// The draft can go into the running turn instead of the queue.
    public let canSteer: Bool
    /// The draft starts a slash command that cannot be used right now, and no
    /// send notice already explains why: ordinary messages could still be
    /// sent, or the agent is mid-turn. The composer says so above the field.
    public let blocksSlashCommand: Bool
    public let showsSend: Bool
    public let showsStop: Bool
    public let showsMic: Bool
    /// The record bar has taken the footer's place.
    public let showsRecordBar: Bool
    /// The mic shows a spinner and takes no presses.
    public let micIsBusy: Bool
    /// The mic shows its unavailable glyph; a tap tries again.
    public let micIsUnavailable: Bool
    /// A quote is staged with the draft.
    public let hasQuote: Bool
    /// Why the quoted question cannot be sent, worth a line above the field.
    /// Nil without a quote, when it can be sent, and when the only thing
    /// missing is the question itself.
    public let quoteNotice: ChatQuoteProblem?

    /// What the primary button is for. It keeps its meaning while the button
    /// is off, so a Queue held back by files still reads as Queue.
    public let primaryAction: PrimaryAction
    /// Why the primary button is off, when there is something to say. Nil
    /// while it can be pressed and while the draft is simply empty.
    public let submitBlockedReason: String?
    /// The draft's Steer button: absent where steering is not offered or
    /// cannot apply to this draft, off with a reason while it is held.
    public let steer: ChatControl
    /// The Stop button, exactly as the host offers it.
    public let stop: ChatControl
    /// The running turn that Steer and Stop name, when the host names one.
    public let turnID: String?

    /// - Parameters:
    ///   - canSend: the host takes a message now.
    ///   - canQueue: while it cannot, the message may wait instead.
    ///   - hostQueues: the host takes it now but holds it until the turn ends.
    ///   - hasSendNotice: the composer already explains why sending is off.
    public init(
        draft: String,
        canSend: Bool,
        canQueue: Bool = false,
        hostQueues: Bool = false,
        hasSendNotice: Bool = false,
        stagedFileCount: Int,
        isUploading: Bool,
        canUseSlashCommands: Bool,
        canStop: Bool,
        canSteer: Bool = false,
        recording: ChatRecordingPhase = .notOffered,
        hasQuote: Bool = false,
        quoteProblem: ChatQuoteProblem? = nil
    ) {
        let destination: ChatWaitingMessage.Location? =
            canSend && hostQueues ? .host : !canSend && canQueue ? .device : nil
        self.init(
            draft: draft,
            canSend: canSend,
            canQueue: canQueue,
            hostQueues: hostQueues,
            hasSendNotice: hasSendNotice,
            stagedFileCount: stagedFileCount,
            isUploading: isUploading,
            canUseSlashCommands: canUseSlashCommands,
            stop: canStop ? .enabled : .absent,
            turnSteer: canSteer ? .enabled : .absent,
            turnID: nil,
            recording: recording,
            hasQuote: hasQuote,
            quoteProblem: quoteProblem,
            destination: destination,
            hostReason: nil,
            commandReason: nil
        )
    }

    /// The same rules read from a composer and the turn beside it.
    ///
    /// - Parameter quote: the staged quote, if any. It is checked against
    ///   `composer.quoting` with this draft.
    public init(draft: String, composer: ChatComposerState, turn: ChatTurnControls, quote: ChatQuote? = nil) {
        let submit = composer.submit
        let fileCount = composer.attachments.items.count
        let control = fileCount > 0 ? submit.files : submit.message
        let allowed = control.isEnabled
        let quoteProblem = quote.flatMap {
            composer.quoting.sendingProblem(question: draft, quote: $0, stagedFileCount: fileCount, mode: submit.mode)
        }
        let destination: ChatWaitingMessage.Location? = switch submit.mode {
        case .send: nil
        case .queueOnHost: .host
        case .queueOnDevice: .device
        }
        self.init(
            draft: draft,
            canSend: submit.mode != .queueOnDevice && allowed,
            canQueue: submit.mode == .queueOnDevice && allowed,
            hostQueues: submit.mode == .queueOnHost,
            hasSendNotice: composer.sendNotice != nil,
            stagedFileCount: fileCount,
            isUploading: composer.isSubmitting,
            canUseSlashCommands: composer.useCommands.isEnabled,
            stop: turn.cancel,
            turnSteer: turn.turnID == nil ? .absent : turn.steer,
            turnID: turn.turnID,
            recording: composer.recording.phase,
            hasQuote: quote != nil,
            quoteProblem: quoteProblem,
            destination: destination,
            hostReason: allowed ? nil : control.disabledReason ?? composer.sendNotice?.title,
            commandReason: composer.useCommands.disabledReason
        )
    }

    /// - Parameters:
    ///   - turnSteer: the host's Steer control, already absent without a turn.
    ///   - destination: where the primary button would queue; nil sends.
    ///   - hostReason: why the host's own submit control is off.
    ///   - commandReason: why slash commands are off.
    private init(
        draft: String,
        canSend: Bool,
        canQueue: Bool,
        hostQueues: Bool,
        hasSendNotice: Bool,
        stagedFileCount: Int,
        isUploading: Bool,
        canUseSlashCommands: Bool,
        stop: ChatControl,
        turnSteer: ChatControl,
        turnID: String?,
        recording: ChatRecordingPhase,
        hasQuote: Bool,
        quoteProblem: ChatQuoteProblem?,
        destination: ChatWaitingMessage.Location?,
        hostReason: String?,
        commandReason: String?
    ) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFiles = stagedFileCount > 0
        let isSlashCommand = text.hasPrefix("/")
        hasContent = !text.isEmpty || hasFiles
        // A quote never waits: the button keeps its send glyph and is off.
        queues = !hasQuote && ((canSend && hostQueues) || (!canSend && canQueue && !hasFiles))
        let recordingHoldsDraft = recording == .preparing || recording == .listening || recording == .transcribing
        let commandAllowed = !isSlashCommand || canUseSlashCommands
        canSubmit = (canSend || queues)
            && commandAllowed
            && !isUploading
            && hasContent
            && !recordingHoldsDraft
            && (!hasQuote || quoteProblem == nil)
        // With a quote staged, its own notice explains a command.
        blocksSlashCommand = isSlashCommand && !canUseSlashCommands && !hasSendNotice && !hasQuote
        self.hasQuote = hasQuote
        quoteNotice = hasQuote && quoteProblem != .needsQuestion ? quoteProblem : nil

        primaryAction = hasQuote ? .send : destination.map(PrimaryAction.queue) ?? .send
        let commandReason = commandReason ?? "Slash commands need an idle turn."
        submitBlockedReason = if canSubmit || !hasContent {
            nil
        } else if recordingHoldsDraft {
            "Wait for dictation to finish."
        } else if isUploading {
            "Still sending the last message."
        } else if hasQuote, let quoteProblem {
            quoteProblem.message
        } else if let hostReason {
            hostReason
        } else if primaryAction == .queue(.device) && hasFiles {
            Self.filesCannotWaitReason
        } else if !commandAllowed {
            commandReason
        } else {
            nil
        }

        // Steer is drawn only beside Queue, for a draft it could carry.
        steer = if !turnSteer.isOffered || !primaryAction.queues || hasFiles || hasQuote || !hasContent {
            .absent
        } else if let held = turnSteer.disabledReason {
            .disabled(reason: held)
        } else if isSlashCommand {
            .disabled(reason: "A slash command can't steer a turn.")
        } else if !canSubmit || !queues {
            .disabled(reason: submitBlockedReason ?? "This message can't go into the turn right now.")
        } else {
            .enabled
        }
        canSteer = steer.isEnabled
        self.stop = stop
        self.turnID = turnID
        showsStop = stop.isOffered
        showsSend = !stop.isOffered || hasContent
        showsMic = recording != .notOffered
        showsRecordBar = recording == .listening
        micIsBusy = recording == .preparing || recording == .transcribing
        if case .unavailable = recording { micIsUnavailable = true } else { micIsUnavailable = false }
    }

    /// When a tap would take effect, said beside the buttons before it: how
    /// Queue and Steer differ when both are drawn, or that Queue waits. Nil
    /// when the draft would be sent now or there is nothing to submit.
    public var timingHint: String? {
        guard primaryAction.queues, hasContent else { return nil }
        return steer.isOffered ? Self.queueOrSteerHint : Self.queueHint
    }

    /// Why buttons that are drawn are off, one line for each thing the person
    /// is not already being told.
    ///
    /// - Parameter alreadySaid: reasons already on screen, such as the send
    ///   notice's title. They are not repeated.
    public func explanations(alreadySaid: [String] = []) -> [String] {
        var said = Set(alreadySaid)
        var lines: [String] = []
        for (control, reason) in [
            ("", submitBlockedReason),
            ("Steer: ", steer.disabledReason),
            ("Stop: ", stop.disabledReason),
        ] {
            guard let reason, said.insert(reason).inserted else { continue }
            lines.append(control + reason)
        }
        return lines
    }

    /// The SF Symbol on the primary button.
    public var sendSymbol: String { primaryAction.queues ? "clock.arrow.circlepath" : "arrow.up" }

    /// The primary button's VoiceOver label.
    public func sendAccessibilityLabel(isUploading: Bool) -> String {
        isUploading ? "Sending attachments" : primaryAction.queues ? "Queue message" : "Send"
    }

    // MARK: - What a tap emits

    /// The one intent a tap on the primary button emits, or nil when it is
    /// off. A Send stays a Send: if the host can no longer take it, the host
    /// refuses it rather than queueing it.
    public func submitIntent(for message: ChatOutgoingMessage) -> ChatIntent? {
        guard canSubmit else { return nil }
        switch primaryAction {
        case .send:
            return .send(message)
        case .queue(let location):
            var queuedMessage = message
            queuedMessage.offeredQueueLocation = location
            return .queue(queuedMessage)
        }
    }

    /// The one intent a tap on Steer emits, naming the turn it was drawn
    /// for, or nil when Steer is not enabled or no turn is named.
    public func steerIntent(for message: ChatOutgoingMessage) -> ChatIntent? {
        guard steer.isEnabled, let turnID else { return nil }
        return .steer(message, turnID: turnID)
    }

    /// The one intent a tap on Stop emits, whatever the draft and the
    /// waiting messages hold, or nil when Stop is not enabled.
    public var stopIntent: ChatIntent? {
        stop.isEnabled ? .cancelTurn(turnID: turnID) : nil
    }
}
