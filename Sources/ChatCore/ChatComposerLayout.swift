import Foundation

/// Which controls the composer's footer row shows, and whether its primary
/// button would send, queue or wait.
///
/// The footer reads `[+] … [mic] [send/queue] [stop]`. These rules are the
/// ones the composer has always applied; they live here so the view and the
/// tests read the same answer:
///
/// - A file alone is a message: text is not required beside it.
/// - While the host cannot take a message the button queues it instead, but
///   files are never queued, so with any staged the button waits.
/// - A slash command needs an idle turn (`canUseSlashCommands`); it is never
///   sent or queued otherwise.
/// - Stop takes Send's place while the draft is empty, and Send comes back
///   beside it once there is something to send.
/// - The mic shows whenever this build offers dictation, including after a
///   failed attempt, when it reads as unavailable and a tap tries again.
/// - While dictation is listening the record bar replaces the footer, so
///   Send/Queue and Stop are hidden with it. They keep their slots
///   (`showsSend`, `showsStop`) so the mic does not move under a finger that
///   is holding it to talk.
/// - From the moment dictation starts until its text has landed in the draft,
///   nothing is sent: the draft is about to change.
public struct ChatComposerLayout: Equatable, Sendable {
    /// There is text, or at least one staged file.
    public let hasContent: Bool
    /// The primary button queues the message rather than sending it now.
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
        recording: ChatRecordingPhase = .notOffered
    ) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFiles = stagedFileCount > 0
        let isSlashCommand = text.hasPrefix("/")
        hasContent = !text.isEmpty || hasFiles
        queues = (canSend && hostQueues) || (!canSend && canQueue && !hasFiles)
        let recordingHoldsDraft = recording == .preparing || recording == .listening || recording == .transcribing
        canSubmit = (canSend || queues)
            && (!isSlashCommand || canUseSlashCommands)
            && !isUploading
            && hasContent
            && !recordingHoldsDraft
        self.canSteer = canSteer && queues && canSubmit && !isSlashCommand && !hasFiles
        blocksSlashCommand = isSlashCommand && !canUseSlashCommands && !hasSendNotice
        showsStop = canStop
        showsSend = !canStop || hasContent
        showsMic = recording != .notOffered
        showsRecordBar = recording == .listening
        micIsBusy = recording == .preparing || recording == .transcribing
        if case .unavailable = recording { micIsUnavailable = true } else { micIsUnavailable = false }
    }

    /// The same rules read from a composer and the turn beside it.
    public init(draft: String, composer: ChatComposerState, turn: ChatTurnControls) {
        let submit = composer.submit
        let fileCount = composer.attachments.items.count
        let allowed = (fileCount > 0 ? submit.files : submit.message).isEnabled
        self.init(
            draft: draft,
            canSend: submit.mode != .queueOnDevice && allowed,
            canQueue: submit.mode == .queueOnDevice && allowed,
            hostQueues: submit.mode == .queueOnHost,
            hasSendNotice: composer.sendNotice != nil,
            stagedFileCount: fileCount,
            isUploading: composer.isSubmitting,
            canUseSlashCommands: composer.useCommands.isEnabled,
            canStop: turn.cancel.isOffered,
            canSteer: turn.steer.isEnabled && turn.turnID != nil,
            recording: composer.recording.phase
        )
    }

    /// The SF Symbol on the primary button.
    public var sendSymbol: String { queues ? "clock.arrow.circlepath" : "arrow.up" }

    /// The primary button's VoiceOver label.
    public func sendAccessibilityLabel(isUploading: Bool) -> String {
        isUploading ? "Sending attachments" : queues ? "Queue message" : "Send"
    }
}
