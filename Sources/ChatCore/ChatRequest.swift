import Foundation

/// What a request is about. It picks the title and symbol; what the request
/// offers is in its options, questions and form.
public enum ChatRequestKind: Equatable, Sendable {
    /// A permission with nothing more specific known about it.
    case permission
    case question
    case command
    case fileChange
    case network
    case additionalPermissions
    case tool
    case appAccess
    case browser
    case planApproval
    case form
    case link
    case signIn

    public var title: String {
        switch self {
        case .permission: "Permission requested"
        case .question: "Question"
        case .command: "Run command"
        case .fileChange: "File change requested"
        case .network: "Network access requested"
        case .additionalPermissions: "Additional permissions requested"
        case .tool: "Tool approval requested"
        case .appAccess: "App access requested"
        case .browser: "Browser action requested"
        case .planApproval: "Plan ready for approval"
        case .form: "Information requested"
        case .link: "Action requested"
        case .signIn: "Sign-in requested"
        }
    }

    public var symbolName: String {
        switch self {
        case .permission, .additionalPermissions: "lock.shield"
        case .question: "questionmark.bubble"
        case .command: "terminal"
        case .fileChange: "doc.badge.ellipsis"
        case .network: "network"
        case .tool: "wrench.and.screwdriver"
        case .appAccess: "macwindow"
        case .browser: "safari"
        case .planApproval: "list.bullet.clipboard"
        case .form: "list.bullet.rectangle"
        case .link: "link"
        case .signIn: "person.badge.key"
        }
    }
}

/// Something the agent is waiting on, or once was.
///
/// While it is awaiting an answer it is a marker in the transcript and its
/// controls replace the composer. Once settled, the row keeps the prompt and
/// how it ended.
///
/// A request offers one way of answering: its `questions` if it has any,
/// otherwise its `options`, some of which may carry a typed reply or `form`.
public struct ChatRequest: Identifiable, Equatable, Sendable {
    /// The transcript row.
    public let id: String
    /// What an answer must target. Never inferred from position, and what
    /// half-written answers are kept under.
    public let requestID: String
    public var kind: ChatRequestKind
    public var prompt: String
    public var details: [ChatRequestDetail]
    /// True only for the request the host names as pending: an older row
    /// still marked pending is history, not something to answer.
    public var isAwaitingAnswer: Bool
    /// Whether it can be answered here. Absent when only another place can.
    public var answering: ChatControl
    /// Where to answer when not here, short enough for the marker: "Answer at
    /// terminal".
    public var answerElsewhere: String?
    /// Said in place of controls this version cannot offer, such as a form it
    /// cannot express.
    public var fallback: String?
    public var options: [ChatRequestOption]
    public var questions: [ChatQuestion]
    /// The fields an option marked `.form` submits. Nil when the form cannot
    /// be expressed; such an option then stays off and `fallback` says why.
    public var form: ChatForm?
    public var link: ChatRequestLink?
    /// The longest typed reply the host takes, in UTF-8 bytes.
    public var maximumTextBytes: Int?
    /// How a settled request ended: "Allowed once on phone".
    public var outcome: String?
    /// The latest answer given here, if any.
    public var answer: ChatAnswerStatus?

    public init(
        id: String,
        requestID: String,
        kind: ChatRequestKind,
        prompt: String,
        details: [ChatRequestDetail] = [],
        isAwaitingAnswer: Bool = false,
        answering: ChatControl = .absent,
        answerElsewhere: String? = nil,
        fallback: String? = nil,
        options: [ChatRequestOption] = [],
        questions: [ChatQuestion] = [],
        form: ChatForm? = nil,
        link: ChatRequestLink? = nil,
        maximumTextBytes: Int? = nil,
        outcome: String? = nil,
        answer: ChatAnswerStatus? = nil
    ) {
        self.id = id
        self.requestID = requestID
        self.kind = kind
        self.prompt = prompt
        self.details = details
        self.isAwaitingAnswer = isAwaitingAnswer
        self.answering = answering
        self.answerElsewhere = answerElsewhere
        self.fallback = fallback
        self.options = options
        self.questions = questions
        self.form = form
        self.link = link
        self.maximumTextBytes = maximumTextBytes
        self.outcome = outcome
        self.answer = answer
    }

    /// Whether answer controls are drawn. An answer on its way or applied is
    /// not offered again; any other outcome takes a new explicit tap.
    public var offersAnswers: Bool {
        isAwaitingAnswer && answering.isOffered && (answer?.allowsAnotherAnswer ?? true)
    }

    /// The answer choosing an option would give, or nil while it cannot be
    /// given: the request is not answerable, or the reply or form it needs is
    /// missing or invalid. A button is enabled exactly when this is not nil.
    public func answer(
        choosing option: ChatRequestOption,
        reply: String = "",
        form draft: ChatFormDraft = ChatFormDraft()
    ) -> ChatRequestAnswer? {
        guard offersAnswers, answering.isEnabled, questions.isEmpty, options.contains(option) else { return nil }
        switch option.needs {
        case .nothing:
            return ChatRequestAnswer(requestID: requestID, content: .option(id: option.id, text: nil))
        case .text:
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, fits(text) else { return nil }
            return ChatRequestAnswer(requestID: requestID, content: .option(id: option.id, text: text))
        case .form:
            guard let values = form.flatMap({ draft.submission(for: $0) }) else { return nil }
            return ChatRequestAnswer(requestID: requestID, content: .form(optionID: option.id, values: values))
        }
    }

    /// The answer to every question, or nil until each has one.
    public func answer(from draft: ChatQuestionDraft) -> ChatRequestAnswer? {
        guard offersAnswers, answering.isEnabled, !questions.isEmpty else { return nil }
        let answers = draft.answers(for: questions)
        guard answers.allSatisfy({ !$0.text.isEmpty && fits($0.text) }) else { return nil }
        return ChatRequestAnswer(requestID: requestID, content: .questions(answers))
    }

    private func fits(_ text: String) -> Bool {
        maximumTextBytes.map { text.utf8.count <= $0 } ?? true
    }
}

/// One button. The host app gives every option an identifier unique in its
/// request, including plain choices that arrive as bare text.
public struct ChatRequestOption: Identifiable, Equatable, Sendable {
    /// What has to be filled in before the option can be chosen.
    public enum Requirement: Equatable, Sendable {
        case nothing
        case text
        case form
    }

    public let id: String
    public var label: String
    public var needs: Requirement
    /// An answer in the agent's own words, which can be a sentence long, not
    /// a named action such as "Allow once". It is drawn across the full width.
    public var isPlainChoice: Bool

    public init(id: String, label: String, needs: Requirement = .nothing, isPlainChoice: Bool = false) {
        self.id = id
        self.label = label
        self.needs = needs
        self.isPlainChoice = isPlainChoice
    }
}

/// A page the request asks the person to open. The host app has already
/// checked that the address is one it is willing to open.
public struct ChatRequestLink: Equatable, Sendable {
    public var url: URL
    public var label: String
    /// The option to answer with once the page has opened, if any.
    public var optionID: String?

    public init(url: URL, label: String = "Open link", optionID: String? = nil) {
        self.url = url
        self.label = label
        self.optionID = optionID
    }
}

/// One fact about a request, in the order to show it.
public struct ChatRequestDetail: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case field(label: String, value: String)
        /// A command or other text to show exactly as written.
        case code(String)
        /// A path, host or other single monospaced line.
        case line(String)
        case diff(String)
        case fileChange(ChatFileChange)
        /// Longer Markdown behind a disclosure, such as a plan.
        case document(title: String, markdown: String)
    }

    /// Unique within the request.
    public let id: String
    public var content: Content

    public init(id: String, content: Content) {
        self.id = id
        self.content = content
    }
}

/// What happened to an answer given here.
public struct ChatAnswerStatus: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case submitting
        case submitted
        /// The host declined to apply it. An expected outcome, not an error.
        case refused(String)
        /// It may or may not have been applied.
        case uncertain(String)
        /// It never left the device.
        case notSent(String)
    }

    /// The answer in the person's words: the label of what they chose.
    public var choice: String
    /// Reasons are whole sentences, or empty.
    public var outcome: Outcome

    public init(choice: String, outcome: Outcome) {
        self.choice = choice
        self.outcome = outcome
    }

    /// Whether the choices are offered again. An answer on its way or already
    /// applied is offered once; any other outcome takes a new explicit choice.
    public var allowsAnotherAnswer: Bool {
        switch outcome {
        case .submitting, .submitted: false
        case .refused, .uncertain, .notSent: true
        }
    }

    /// Whether a settled request row still has something to say about this
    /// answer. One that went through is already told by the row's outcome.
    public var explainsSettledRequest: Bool { allowsAnotherAnswer }

    public var title: String {
        switch outcome {
        case .submitting: "Sending “\(choice)”…"
        case .submitted: "Sent “\(choice)”"
        case .refused: "“\(choice)” was not applied"
        case .uncertain: "“\(choice)” may have been applied"
        case .notSent: "“\(choice)” was not sent"
        }
    }

    public var detail: String? {
        switch outcome {
        case .submitting: nil
        case .submitted: "Waiting for the agent to take the answer."
        case .refused(let reason): Self.join(reason, "Choose again if the request is still open.")
        case .uncertain(let reason): Self.join(reason, "Check the transcript before answering again.")
        case .notSent(let reason): Self.join(reason, "Choose again once connected.")
        }
    }

    private static func join(_ reason: String, _ advice: String) -> String {
        reason.isEmpty ? advice : reason + " " + advice
    }
}
