import Foundation

/// A passage the person selected in one of the agent's replies, to ask about.
///
/// It is a snapshot: once staged, later tokens, a closed fence or a cancelled
/// turn cannot change it. It holds only the characters that were selected, as
/// they were drawn: no link targets, styling, tool data or surrounding text.
///
/// The identifiers are local provenance. They say where the passage came
/// from so a host app can scope it, and they never travel with the message:
/// `ChatQuoteFormat` writes only `text`.
public struct ChatQuote: Identifiable, Equatable, Sendable {
    /// This selection, so a replacement is told apart from the one before.
    public let id: String
    /// The conversation it was selected in. A quote never outlives it.
    public let conversationID: String
    /// The reply it was selected from.
    public let messageID: String
    /// Exactly the selected characters, with any leading and trailing line
    /// breaks removed. Indentation, tabs, blank lines inside and emoji stay.
    public let text: String

    public init(id: String = UUID().uuidString, conversationID: String, messageID: String, text: String) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.text = text
    }

    /// The selected characters of `string`, or nil when the range cannot be
    /// quoted: empty, out of bounds, splitting a character, or nothing but
    /// whitespace.
    ///
    /// `range` counts UTF-16 code units, as a text view's selection does.
    /// Line breaks before the first line and after the last are dropped,
    /// because whole-line selections usually carry one; everything else is
    /// kept as it is.
    public static func excerpt(of string: String, utf16Range range: NSRange) -> String? {
        guard range.location != NSNotFound, range.location >= 0, range.length > 0 else { return nil }
        let utf16 = string.utf16
        guard range.location + range.length <= utf16.count else { return nil }
        let lower = utf16.index(utf16.startIndex, offsetBy: range.location)
        let upper = utf16.index(lower, offsetBy: range.length)
        // Both ends must fall between characters, never inside a surrogate
        // pair or a composed character.
        guard let start = lower.samePosition(in: string), let end = upper.samePosition(in: string) else { return nil }
        let selected = String(string[start..<end])
        let trimmed = selected.trimmingLineBreaks()
        guard trimmed.contains(where: { !$0.isWhitespace }) else { return nil }
        return trimmed
    }
}

/// How a quote is offered, and how much it may hold. A host that leaves it
/// alone gets no quote action at all.
public struct ChatQuoting: Equatable, Sendable {
    /// The suggested budget for one excerpt: 2 KiB of UTF-8.
    public static let defaultExcerptByteLimit = 2048

    /// Whether "Ask about this" is offered on the agent's replies. Absent by
    /// default. Disabled shows the action off, with the reason.
    public var control: ChatControl
    /// The most one excerpt may hold, in UTF-8 bytes. A longer selection is
    /// not clipped: the person is asked to select less.
    public var excerptByteLimit: Int
    /// The most the whole outgoing body may hold, in UTF-8 bytes, framing
    /// and question included. Nil when the host knows of no limit.
    public var messageByteLimit: Int?

    public init(
        control: ChatControl = .absent,
        excerptByteLimit: Int = ChatQuoting.defaultExcerptByteLimit,
        messageByteLimit: Int? = nil
    ) {
        self.control = control
        self.excerptByteLimit = excerptByteLimit
        self.messageByteLimit = messageByteLimit
    }

    /// Why this excerpt cannot be staged, or nil when it can.
    public func stagingProblem(_ excerpt: String) -> ChatQuoteProblem? {
        if let reason = control.disabledReason { return .unavailable(reason) }
        guard control.isEnabled else { return .unavailable("Quoting is not available here.") }
        let bytes = excerpt.utf8.count
        if bytes > excerptByteLimit { return .excerptTooLong(bytes: bytes, limit: excerptByteLimit) }
        return nil
    }

    /// Why a question with this quote cannot be sent as things stand, or nil
    /// when it can. Read with the same draft and quote that will be sent.
    ///
    /// The first release sends a written question and one excerpt, directly:
    /// no files, no slash command, nothing queued on this device or by the
    /// host, and never steered into a running turn.
    public func sendingProblem(
        question: String, quote: ChatQuote, stagedFileCount: Int, mode: ChatSubmitControl.Mode
    ) -> ChatQuoteProblem? {
        if let reason = control.disabledReason { return .unavailable(reason) }
        guard control.isEnabled else { return .unavailable("Quoting is not available here.") }
        let written = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if written.isEmpty { return .needsQuestion }
        if written.hasPrefix("/") { return .withCommand }
        if stagedFileCount > 0 { return .withFiles }
        let excerptBytes = quote.text.utf8.count
        if excerptBytes > excerptByteLimit { return .excerptTooLong(bytes: excerptBytes, limit: excerptByteLimit) }
        if let limit = messageByteLimit {
            let bytes = ChatQuoteFormat.body(question: question, quote: quote).utf8.count
            if bytes > limit { return .messageTooLong(bytes: bytes, limit: limit) }
        }
        if mode != .send { return .notNow }
        return nil
    }
}

/// Why a quote cannot be staged or sent. Nothing is clipped or dropped to
/// make it fit: the person changes the selection or the question.
public enum ChatQuoteProblem: Equatable, Sendable {
    case unavailable(String)
    /// A quote alone is not a message.
    case needsQuestion
    case withFiles
    case withCommand
    case excerptTooLong(bytes: Int, limit: Int)
    case messageTooLong(bytes: Int, limit: Int)
    /// The host cannot take the message directly right now. A quote never
    /// waits on this device or in the host's queue.
    case notNow

    /// A sentence a person can read.
    public var message: String {
        switch self {
        case .unavailable(let reason): reason
        case .needsQuestion: "Write a question to send with the quote."
        case .withFiles: "A quote can't be sent with files yet. Remove the files or the quote."
        case .withCommand: "A quote can't be sent with a slash command. Remove the command or the quote."
        case .excerptTooLong: "That selection is too long to quote. Select less."
        case .messageTooLong: "This message is too long to send. Shorten the question or quote less."
        case .notNow: "A question with a quote can be sent when the agent is ready."
        }
    }
}

/// The plain text a quoted question is sent as. Both host apps use this one
/// formatter, so the agent, the transcript and recovery see the same bytes.
///
/// ```text
/// Quoted excerpt
/// >     let count = 2
/// >     publish(count)
///
/// Why is count published here?
/// ```
///
/// Every physical line of the excerpt, blank ones included, is led by `> `.
/// The fixed header keeps an excerpt from reading as a slash command or a
/// harness card. The question follows a blank line with its own leading and
/// trailing whitespace removed.
public enum ChatQuoteFormat {
    public static let header = "Quoted excerpt"
    public static let linePrefix = "> "

    /// The body to send: the question alone without a quote, otherwise the
    /// framed excerpt and then the question.
    public static func body(question: String, quote: ChatQuote?) -> String {
        guard let quote else { return question }
        return body(question: question, excerpt: quote.text)
    }

    public static func body(question: String, excerpt: String) -> String {
        let lines = lines(of: excerpt).map { linePrefix + $0 }
        let written = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([header] + lines).joined(separator: "\n") + "\n\n" + written
    }

    /// Splits on LF, CRLF and CR. Each is one physical line break.
    static func lines(of text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var scalars = text.unicodeScalars.makeIterator()
        var pending = scalars.next()
        while let scalar = pending {
            pending = scalars.next()
            switch scalar {
            case "\n":
                lines.append(current)
                current = ""
            case "\r":
                lines.append(current)
                current = ""
                if pending == "\n" { pending = scalars.next() }
            default:
                current.unicodeScalars.append(scalar)
            }
        }
        lines.append(current)
        return lines
    }
}

private extension String {
    func trimmingLineBreaks() -> String {
        let breaks: Set<Unicode.Scalar> = ["\n", "\r"]
        var scalars = Substring(self).unicodeScalars[...]
        while let first = scalars.first, breaks.contains(first) { scalars.removeFirst() }
        while let last = scalars.last, breaks.contains(last) { scalars.removeLast() }
        return String(scalars)
    }
}
