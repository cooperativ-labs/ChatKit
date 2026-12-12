import Foundation

/// A typed form. The host app builds one only when it can express every
/// field; otherwise the request carries no form and says so in its fallback.
public struct ChatForm: Equatable, Sendable {
    public var fields: [ChatFormField]

    public init(fields: [ChatFormField]) {
        self.fields = fields
    }
}

public enum ChatFormValue: Equatable, Sendable {
    case text(String)
    case boolean(Bool)
    case integer(Int64)
    case number(Double)
    /// One of the field's options, by identifier.
    case option(id: String)
}

public struct ChatFormField: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text
        case boolean
        case integer
        case number
        /// One of `options`.
        case choice
    }

    public struct Option: Identifiable, Equatable, Sendable {
        public let id: String
        public var label: String

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    /// Unique within the form; what the value is submitted under.
    public let id: String
    public var label: String
    public var help: String?
    public var kind: Kind
    public var options: [Option]
    public var isRequired: Bool
    public var defaultValue: ChatFormValue?
    /// Limits on a text field, in Unicode scalars and in UTF-8 bytes.
    public var minimumLength: Int?
    public var maximumLength: Int?
    public var maximumBytes: Int?
    /// Limits on an integer or number field, inclusive.
    public var minimum: Double?
    public var maximum: Double?

    public init(
        id: String,
        label: String,
        help: String? = nil,
        kind: Kind,
        options: [Option] = [],
        isRequired: Bool = false,
        defaultValue: ChatFormValue? = nil,
        minimumLength: Int? = nil,
        maximumLength: Int? = nil,
        maximumBytes: Int? = nil,
        minimum: Double? = nil,
        maximum: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.help = help
        self.kind = kind
        self.options = options
        self.isRequired = isRequired
        self.defaultValue = defaultValue
        self.minimumLength = minimumLength
        self.maximumLength = maximumLength
        self.maximumBytes = maximumBytes
        self.minimum = minimum
        self.maximum = maximum
    }

    /// The value in the field's own type, or nil if the field cannot take it.
    /// Numbers are typed as text, so text is read as one here.
    public func accepted(_ value: ChatFormValue) -> ChatFormValue? {
        switch (kind, value) {
        case (.text, .text(let text)):
            let length = text.unicodeScalars.count
            guard length >= (minimumLength ?? 0),
                  maximumLength.map({ length <= $0 }) ?? true,
                  maximumBytes.map({ text.utf8.count <= $0 }) ?? true else { return nil }
            return value
        case (.boolean, .boolean):
            return value
        case (.choice, .option(let id)):
            return options.contains { $0.id == id } ? value : nil
        case (.integer, .integer(let number)), (.number, .integer(let number)):
            return isInRange(Double(number)) ? value : nil
        case (.number, .number(let number)):
            return isInRange(number) ? value : nil
        case (.integer, .text(let text)):
            guard let number = Int64(text), isInRange(Double(number)) else { return nil }
            return .integer(number)
        case (.number, .text(let text)):
            guard let number = Double(text), isInRange(number) else { return nil }
            return .number(number)
        default:
            return nil
        }
    }

    private func isInRange(_ number: Double) -> Bool {
        number.isFinite && minimum.map { number >= $0 } ?? true && maximum.map { number <= $0 } ?? true
    }
}

/// Half-filled form values. A field not touched shows its default; one that
/// was cleared has no value, even if it has a default.
public struct ChatFormDraft: Equatable, Sendable {
    private var values: [String: ChatFormValue] = [:]
    private var cleared: Set<String> = []

    public init() {}

    public func value(for field: ChatFormField) -> ChatFormValue? {
        cleared.contains(field.id) ? nil : values[field.id] ?? field.defaultValue
    }

    /// The value as a text field shows it.
    public func text(for field: ChatFormField) -> String {
        switch value(for: field) {
        case .text(let text): text
        case .integer(let number): String(number)
        case .number(let number): String(number)
        case .boolean, .option, nil: ""
        }
    }

    public mutating func set(_ value: ChatFormValue?, for field: ChatFormField) {
        values[field.id] = value
        if value == nil { cleared.insert(field.id) } else { cleared.remove(field.id) }
    }

    /// Values by field identifier, or nil while a required field is empty or
    /// any field holds something it cannot take.
    public func submission(for form: ChatForm) -> [String: ChatFormValue]? {
        var submission: [String: ChatFormValue] = [:]
        for field in form.fields {
            if let value = value(for: field) {
                guard let accepted = field.accepted(value) else { return nil }
                submission[field.id] = accepted
            } else if field.isRequired {
                return nil
            }
        }
        return submission
    }
}
