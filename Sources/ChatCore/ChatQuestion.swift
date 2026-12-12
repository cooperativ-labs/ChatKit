import Foundation

/// One question with offered answers, or none. A free-text answer is always
/// possible beside them.
public struct ChatQuestion: Identifiable, Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        /// Unique within the question, and what the answer says.
        public var label: String
        public var description: String
        public var id: String { label }

        public init(label: String, description: String = "") {
            self.label = label
            self.description = description
        }
    }

    /// Unique within the request.
    public let id: String
    public var header: String?
    public var text: String
    public var options: [Option]
    public var allowsMultiple: Bool

    public init(id: String, header: String? = nil, text: String, options: [Option] = [], allowsMultiple: Bool = false) {
        self.id = id
        self.header = header
        self.text = text
        self.options = options
        self.allowsMultiple = allowsMultiple
    }
}

public struct ChatQuestionAnswer: Equatable, Sendable {
    public let questionID: String
    /// Chosen labels, in the order they were offered.
    public let selected: [String]
    /// What the person typed, trimmed; nil when they typed nothing.
    public let custom: String?

    public init(questionID: String, selected: [String], custom: String? = nil) {
        self.questionID = questionID
        self.selected = selected
        self.custom = custom
    }

    /// The whole answer as one line. Empty when there is none yet.
    public var text: String { (selected + (custom.map { [$0] } ?? [])).joined(separator: ", ") }
}

/// Half-written answers to a request's questions. Selection order follows the
/// offered options, so multi-select answers are stable across taps.
public struct ChatQuestionDraft: Equatable, Sendable {
    private var selected: [String: Set<String>] = [:]
    private var text: [String: String] = [:]

    public init() {}

    public func isSelected(_ option: ChatQuestion.Option, for question: ChatQuestion) -> Bool {
        selected[question.id, default: []].contains(option.label)
    }

    /// What has been typed, untrimmed, for the text field.
    public func text(for question: ChatQuestion) -> String { text[question.id, default: ""] }

    public mutating func toggle(_ option: ChatQuestion.Option, for question: ChatQuestion) {
        var values = selected[question.id, default: []]
        if values.contains(option.label) {
            values.remove(option.label)
        } else if question.allowsMultiple {
            values.insert(option.label)
        } else {
            values = [option.label]
            text[question.id] = ""
        }
        selected[question.id] = values
    }

    public mutating func setText(_ value: String, for question: ChatQuestion) {
        text[question.id] = value
        if !question.allowsMultiple && !value.isEmpty { selected[question.id] = [] }
    }

    /// One answer per question, in order, including empty ones.
    public func answers(for questions: [ChatQuestion]) -> [ChatQuestionAnswer] {
        questions.map { question in
            let custom = text(for: question).trimmingCharacters(in: .whitespacesAndNewlines)
            return ChatQuestionAnswer(
                questionID: question.id,
                selected: question.options.map(\.label).filter { selected[question.id, default: []].contains($0) },
                custom: custom.isEmpty ? nil : custom
            )
        }
    }
}
