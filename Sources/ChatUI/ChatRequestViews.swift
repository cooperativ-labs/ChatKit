import ChatCore
import SwiftUI

/// A request as it sits in the transcript.
///
/// While it is the one the host waits on, the row is only a marker: the full
/// prompt and its choices are in the controls that replace the composer, so
/// the text is not shown twice. Once settled, the row keeps the prompt, how it
/// settled, and what became of an answer given here that did not apply.
struct ChatRequestCard: View, Equatable {
    let request: ChatRequest

    @Environment(\.chatColors) private var colors

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.request == rhs.request }

    var body: some View {
        if request.isAwaitingAnswer {
            HStack(spacing: 6) {
                Image(systemName: request.kind.symbolName)
                if let place = request.answerElsewhere ?? (request.answering.isOffered ? "Answer below" : nil) {
                    // One under the other when large text leaves no room for both.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(request.kind.title)
                            Text("· \(place)").foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading) {
                            Text(request.kind.title)
                            Text(place).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(request.kind.title)
                }
                Spacer(minLength: 0)
            }
            .chatFont(.caption, .medium)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(colors.request.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("conversation.request.marker")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(request.kind.title, systemImage: request.kind.symbolName)
                    .chatFont(.caption, .medium)
                Text(request.prompt)
                    .chatFont(.callout)
                    .textSelection(.enabled)
                ChatRequestDetails(request: request, includesLink: true)
                if let outcome = request.outcome {
                    Text(outcome)
                        .chatFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let answer = request.answer, answer.explainsSettledRequest {
                    ChatAnswerStatusRow(answer: answer)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colors.request.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityIdentifier("conversation.request.card")
        }
    }
}

/// What a person has filled in for one request and not yet submitted.
struct ChatAnswerDraft: Equatable {
    var reply = ""
    var form = ChatFormDraft()
    var questions = ChatQuestionDraft()
}

/// Half-written answers by request. One request never sees another's, and
/// none of them outlive the conversation they were written in. A request that
/// comes back, after a newer one or a dropped connection, finds its own.
struct ChatAnswerDrafts: Equatable {
    private var conversationID: String?
    private var drafts: [String: ChatAnswerDraft] = [:]

    subscript(conversationID: String, requestID: String) -> ChatAnswerDraft {
        get { conversationID == self.conversationID ? drafts[requestID] ?? ChatAnswerDraft() : ChatAnswerDraft() }
        set {
            if conversationID != self.conversationID { self = ChatAnswerDrafts() }
            self.conversationID = conversationID
            drafts[requestID] = newValue
        }
    }
}

/// The input surface while the host waits on a request. It offers exactly the
/// choices the host sent, or structured questions with free text, and every
/// answer targets the request's exact identifier. An answer on its way or
/// applied is not offered again; any other outcome needs a new explicit tap.
struct ChatRequestControls: View {
    let request: ChatRequest
    @Binding var draft: ChatAnswerDraft
    let onIntent: (ChatIntent) -> Void

    @Environment(\.openURL) private var openURL
    @State private var showsFullPrompt = false

    private var canAnswer: Bool { request.answering.isEnabled }

    var body: some View {
        // As tall as it needs to be, so a short request leaves the transcript
        // its room; a long one scrolls.
        ChatHuggingHeight(maximum: 390) {
            ViewThatFits(in: .vertical) {
                contents
                ScrollView { contents }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.request.controls")
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.kind.title, systemImage: request.kind.symbolName)
                .chatFont(.caption, .medium)
                .foregroundStyle(.secondary)
            if request.questions.isEmpty {
                Text(request.prompt)
                    .chatFont(.callout)
                    .lineLimit(showsFullPrompt ? nil : 8)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("conversation.request.prompt")
                if isLongPrompt {
                    Button(showsFullPrompt ? "Show less" : "Show full request") { showsFullPrompt.toggle() }
                        .chatFont(.caption)
                        .accessibilityIdentifier("conversation.request.expand")
                }
            }
            if !request.details.isEmpty {
                ChatRequestDetails(request: request, includesLink: false)
            }
            if let answer = request.answer {
                ChatAnswerStatusRow(answer: answer)
            }
            if request.answer?.allowsAnotherAnswer ?? true {
                if request.offersAnswers {
                    if request.questions.isEmpty {
                        choices
                    } else {
                        questionForm
                    }
                }
                if let link = request.link, request.questions.isEmpty {
                    linkButton(link)
                }
                if let reason {
                    Label(reason, systemImage: "info.circle").chatFont(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("conversation.request.reason")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Why nothing here can be answered right now, or where to do it.
    private var reason: String? {
        request.answering.isOffered ? request.answering.disabledReason : request.fallback ?? request.answerElsewhere
    }

    /// Opens the page, and answers with the option that stands for having
    /// done so only once it opened.
    private func linkButton(_ link: ChatRequestLink) -> some View {
        Group {
            Button(link.label) {
                openURL(link.url) { accepted in
                    guard accepted, request.offersAnswers, canAnswer, let optionID = link.optionID else { return }
                    onIntent(.answer(ChatRequestAnswer(
                        requestID: request.requestID, content: .option(id: optionID, text: nil)
                    )))
                }
            }
            .buttonStyle(.bordered)
            Text(link.url.host ?? "").chatFont(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Questions

    private var questionForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(request.questions) { question in
                        self.question(question)
                    }
                }
            }
            .frame(maxHeight: 320)
            let answer = request.answer(from: draft.questions)
            Button("Submit answers") {
                if let answer { onIntent(.answer(answer)) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(answer == nil)
            .accessibilityIdentifier("conversation.request.submit")
        }
    }

    private func question(_ question: ChatQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header { Text(header).chatFont(.caption, .semibold) }
            Text(question.text).chatFont(.callout)
            if question.allowsMultiple {
                Text("Select all that apply").chatFont(.caption).foregroundStyle(.secondary)
            }
            ForEach(question.options) { option in
                let isSelected = draft.questions.isSelected(option, for: question)
                Button {
                    draft.questions.toggle(option, for: question)
                } label: {
                    HStack(alignment: .top) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        VStack(alignment: .leading) {
                            Text(option.label)
                            if !option.description.isEmpty {
                                Text(option.description).chatFont(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(!canAnswer)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            TextField("Other answer", text: Binding(
                get: { draft.questions.text(for: question) },
                set: { draft.questions.setText($0, for: question) }
            ), axis: .vertical)
            .lineLimit(1...3)
            .textFieldStyle(.roundedBorder)
            .disabled(!canAnswer)
            .accessibilityLabel("Other answer for \(question.text)")
        }
    }

    // MARK: - Choices and forms

    @ViewBuilder
    private var choices: some View {
        if let form = request.form {
            formFields(form)
        }
        // Said while other answers are still possible: a form that cannot be
        // filled in here can often still be declined here.
        if let fallback = request.fallback {
            Text(fallback).chatFont(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("conversation.request.fallback")
        }
        if request.options.contains(where: { $0.needs == .text }) {
            TextField("Feedback", text: $draft.reply, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .disabled(!canAnswer)
        }
        ForEach(request.options) { option in
            let answer = request.answer(choosing: option, reply: draft.reply, form: draft.form)
            Button {
                if let answer { onIntent(.answer(answer)) }
            } label: {
                if option.isPlainChoice {
                    Text(option.label).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(option.label)
                }
            }
            .buttonStyle(.bordered)
            .disabled(answer == nil)
            .accessibilityIdentifier(
                option.isPlainChoice ? "conversation.request.choice" : "conversation.request.option." + option.id
            )
        }
    }

    private func formFields(_ form: ChatForm) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(form.fields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    if let help = field.help { Text(help).chatFont(.caption).foregroundStyle(.secondary) }
                    switch field.kind {
                    case .choice:
                        picker(field, field.options.map { ($0.label, .option(id: $0.id)) })
                    case .boolean:
                        picker(field, [("Yes", .boolean(true)), ("No", .boolean(false))])
                    case .text, .integer, .number:
                        TextField(field.label, text: Binding(
                            get: { draft.form.text(for: field) },
                            set: { draft.form.set($0.isEmpty ? nil : .text($0), for: field) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .chatNumericKeyboard(field.kind != .text)
                    }
                }
            }
        }
        .disabled(!canAnswer)
    }

    /// A menu shows only its choice, so the field's label is drawn above it;
    /// VoiceOver reads the label from the menu itself.
    @ViewBuilder
    private func picker(_ field: ChatFormField, _ values: [(label: String, value: ChatFormValue)]) -> some View {
        Text(field.label).chatFont(.callout).accessibilityHidden(true)
        Picker(field.label, selection: Binding(
            get: { values.firstIndex { $0.value == draft.form.value(for: field) } },
            set: { draft.form.set($0.map { values[$0].value }, for: field) }
        )) {
            Text(field.isRequired ? "Choose…" : "None").tag(nil as Int?)
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                Text(value.label).tag(Optional(index))
            }
        }
    }

    private var isLongPrompt: Bool {
        request.prompt.count > 400 || request.prompt.filter(\.isNewline).count >= 8
    }
}

/// Its one view's own height, up to `maximum` and what there is room for.
/// `frame(maxHeight:)` takes the whole maximum whatever is inside.
private struct ChatHuggingHeight: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = min(ideal.height, maximum, max(proposal.height ?? .infinity, 0))
        return CGSize(width: proposal.width ?? ideal.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private extension View {
    @ViewBuilder
    func chatNumericKeyboard(_ isNumeric: Bool) -> some View {
        #if os(iOS)
        keyboardType(isNumeric ? .numbersAndPunctuation : .default)
        #else
        self
        #endif
    }
}

/// What happened to an answer. A refusal is an ordinary outcome, drawn in
/// the same quiet style as the rest of the card rather than as an alert.
struct ChatAnswerStatusRow: View {
    let answer: ChatAnswerStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if case .submitting = answer.outcome {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: symbol)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(answer.title).chatFont(.caption, .medium)
                if let detail = answer.detail {
                    Text(detail).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .chatFont(.caption)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation.request.answer")
    }

    private var symbol: String {
        switch answer.outcome {
        case .submitting, .submitted: "checkmark.circle"
        case .refused: "arrow.uturn.backward.circle"
        case .uncertain: "questionmark.circle"
        case .notSent: "wifi.slash"
        }
    }
}

private struct ChatRequestDetails: View {
    let request: ChatRequest
    let includesLink: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(request.details) { detail in
                row(detail.content)
            }
            if includesLink, let link = request.link {
                Link("Open \(link.url.host ?? "link")", destination: link.url)
            }
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func row(_ content: ChatRequestDetail.Content) -> some View {
        switch content {
        case .field(let label, let value):
            LabeledContent(label) { Text(value).textSelection(.enabled) }.chatFont(.caption)
        case .code(let code):
            Text(code).chatFont(.callout, role: .monospace).textSelection(.enabled)
        case .line(let line):
            Text(line).chatFont(.caption, role: .monospace).textSelection(.enabled)
        case .diff(let diff):
            ChatDiffDisclosure(diff: diff)
        case .fileChange(let change):
            Text(change.path).chatFont(.caption, role: .monospace)
            if let summary = change.summary { Text(summary).chatFont(.caption) }
            if let diff = change.diff { ChatDiffDisclosure(diff: diff) }
        case .document(let title, let markdown):
            DisclosureGroup(title) {
                ScrollView { ChatMarkdownView(text: markdown) }
                    .frame(maxHeight: 220)
            }
        }
    }
}
