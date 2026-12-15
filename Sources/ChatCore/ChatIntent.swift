import Foundation

/// Something the person asked for.
///
/// ChatKit reports it once per gesture and changes nothing itself: the result
/// comes back as a new snapshot. The host app re-checks identity, authority
/// and the current state before acting, because the conversation may have
/// moved on since the control was drawn.
///
/// A later minor release may add cases. Handle the ones you know and end the
/// switch with `@unknown default`.
public enum ChatIntent: Equatable, Sendable {
    /// Send the draft now. If that is no longer possible, refuse it: a late
    /// tap on Send must not quietly become Queue. The host app clears the
    /// draft when it takes the message, and only then.
    case send(ChatOutgoingMessage)
    /// Let the draft wait for the agent. The message carries the destination
    /// the composer offered, so hosts can refuse a less durable fallback.
    case queue(ChatOutgoingMessage)
    /// Stop the running turn; nil when the host did not name it.
    case cancelTurn(turnID: String?)
    /// Send the draft into the running turn.
    case steer(ChatOutgoingMessage, turnID: String)

    /// Send a waiting message into the running turn.
    case steerWaiting(messageID: String, turnID: String)
    /// Take a waiting message back into the draft.
    case editWaiting(messageID: String)
    /// Put an earlier plain prompt into the draft. Never submits it.
    case useAsDraft(messageID: String, text: String)
    /// Drop a waiting message without sending it.
    case removeWaiting(messageID: String)
    /// Deal with a send that did not simply succeed.
    case resolveOperation(id: String, action: ChatOperation.Action)

    case loadOlder
    case loadNewer
    /// The reader asked for the newest row. ChatKit scrolls; the host app
    /// brings the newest rows back if they are not shown.
    case jumpToLatest

    case pickFiles(from: ChatAttachmentSource)
    case removeFile(id: String)

    case recording(ChatRecordingGesture)
    case answer(ChatRequestAnswer)
    /// One of the host app's own actions, from a notice or the "+" menu.
    case hostAction(id: String)
}

/// The draft as it was when the person submitted it.
public struct ChatOutgoingMessage: Equatable, Sendable {
    /// Exactly as typed.
    public var text: String
    /// The staged files that were on screen.
    public var fileIDs: [String]
    /// The passage the question is about, kept apart from `text`. The host
    /// app writes the body to send with `ChatQuoteFormat` once it takes the
    /// message, and clears this quote with the draft.
    public var quote: ChatQuote?
    /// Where Queue was offered to wait, before the host rechecks the tap.
    /// Nil for older callers and messages without a queue offer.
    public var offeredQueueLocation: ChatWaitingMessage.Location? = nil

    public init(text: String, fileIDs: [String] = [], quote: ChatQuote? = nil) {
        self.text = text
        self.fileIDs = fileIDs
        self.quote = quote
    }

    /// What the agent receives: `text` alone, or the framed quote and then
    /// `text`.
    public var body: String { ChatQuoteFormat.body(question: text, quote: quote) }
}

/// What the person did with the mic. Taps and holds are told apart before
/// this is emitted.
public enum ChatRecordingGesture: Equatable, Sendable {
    case start
    /// Stop listening and put what was heard in the draft.
    case finish
    /// Abandon the recording and leave the draft alone.
    case discard
}

public struct ChatRequestAnswer: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case option(id: String, text: String?)
        /// Values by field identifier, already in each field's own type.
        case form(optionID: String, values: [String: ChatFormValue])
        case questions([ChatQuestionAnswer])
    }

    /// The request this answers, and no other.
    public let requestID: String
    public let content: Content

    public init(requestID: String, content: Content) {
        self.requestID = requestID
        self.content = content
    }
}
