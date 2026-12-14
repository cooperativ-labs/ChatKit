import ChatCore
import SwiftUI

/// What a person writes with.
///
/// One glass shell in two rows: the text field on top, growing upward as it
/// fills, and a footer row of buttons below it,
/// `[+] … [mic] [steer] [send/queue] [stop]`, wrapping to a second line where
/// they do not fit. Staged files sit inside the
/// shell above the field; command suggestions and the quiet notices sit above
/// the shell. Which buttons show is `ChatComposerLayout`'s decision.
///
/// The field stays editable while offline or while the agent works: the main
/// button then queues the message, and the reason reads as a quiet line above
/// the shell, not an error.
///
/// Nothing here changes the conversation. The draft is the host app's, and it
/// is the host app that clears it once it has taken the message.
///
/// A staged quote sits above the field, apart from the draft: removing it
/// leaves the question alone, and editing or dictating changes only the
/// question. Send carries both, and the host app clears both when it takes
/// the message.
public struct ChatComposer: View {
    private let state: ChatComposerState
    private let turn: ChatTurnControls
    @Binding private var draft: String
    /// The host app's staged quote. Nil when the host app has none to bind.
    private let quoteBinding: Binding<ChatQuote?>?
    private let recordingLevel: (() -> Double)?
    private let onFiles: ([ChatPastedFile]) -> Void
    private let onIntent: (ChatIntent) -> Void
    /// Set when the view around the composer decides who has the keyboard.
    private let outerFocus: Binding<Bool>?

    @State private var ownFocus = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatColors) private var colors

    /// - Parameters:
    ///   - turn: What can be done to the running turn: Stop and Steer.
    ///   - recordingLevel: The microphone level while listening, 0...1. Read
    ///     only by the level meter, so an observable value that changes many
    ///     times a second redraws nothing else. Nil uses the state's own.
    ///   - onFiles: Files pasted or dropped into the field. Called only while
    ///     `state.attachments.pasting` is enabled.
    public init(
        state: ChatComposerState,
        turn: ChatTurnControls = ChatTurnControls(),
        draft: Binding<String>,
        recordingLevel: (() -> Double)? = nil,
        onFiles: @escaping ([ChatPastedFile]) -> Void = { _ in },
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.init(
            state: state, turn: turn, draft: draft, quote: nil, focus: nil,
            recordingLevel: recordingLevel, onFiles: onFiles, onIntent: onIntent
        )
    }

    /// A composer that shows and sends a staged quote.
    ///
    /// - Parameter quote: The host app's staged quote, kept apart from the
    ///   draft. The composer only removes it, when the person asks; the host
    ///   app stages it, scopes it to the conversation, and clears it with the
    ///   draft when it takes the message.
    public init(
        state: ChatComposerState,
        turn: ChatTurnControls = ChatTurnControls(),
        draft: Binding<String>,
        quote: Binding<ChatQuote?>,
        recordingLevel: (() -> Double)? = nil,
        onFiles: @escaping ([ChatPastedFile]) -> Void = { _ in },
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.init(
            state: state, turn: turn, draft: draft, quote: Optional(quote), focus: nil,
            recordingLevel: recordingLevel, onFiles: onFiles, onIntent: onIntent
        )
    }

    init(
        state: ChatComposerState,
        turn: ChatTurnControls,
        draft: Binding<String>,
        quote: Binding<ChatQuote?>?,
        focus: Binding<Bool>?,
        recordingLevel: (() -> Double)?,
        onFiles: @escaping ([ChatPastedFile]) -> Void,
        onIntent: @escaping (ChatIntent) -> Void
    ) {
        self.state = state
        self.turn = turn
        _draft = draft
        quoteBinding = quote
        outerFocus = focus
        self.recordingLevel = recordingLevel
        self.onFiles = onFiles
        self.onIntent = onIntent
    }

    public var body: some View {
        ChatComposerGlassGroup {
            VStack(alignment: .leading, spacing: 6) {
                if !commandPicker.commands.isEmpty {
                    commandSuggestions
                }
                notices
                shell
            }
        }
        .padding(.horizontal, ChatComposerMetrics.horizontalMargin)
        .padding(.vertical, 8)
    }

    private var focus: Binding<Bool> { outerFocus ?? $ownFocus }

    private var quote: ChatQuote? { quoteBinding?.wrappedValue }

    private var layout: ChatComposerLayout {
        ChatComposerLayout(draft: draft, composer: state, turn: turn, quote: quote)
    }

    private var commandPicker: ChatCommandPicker {
        ChatCommandPicker(draft: draft, catalog: state.commands, canSelect: state.useCommands.isEnabled)
    }

    private var message: ChatOutgoingMessage {
        ChatOutgoingMessage(text: draft, fileIDs: state.attachments.items.map(\.id), quote: quote)
    }

    // MARK: - Above the shell

    /// Quiet lines, inset to line up with the field's text.
    private var notices: some View {
        Group {
            if layout.blocksSlashCommand {
                ChatComposerNotice(notice: ChatNotice(
                    id: "commands", kind: .agentState,
                    title: state.useCommands.disabledReason ?? "Slash commands are not available here."
                ), onIntent: onIntent)
            }
            if let notice = state.sendNotice {
                ChatComposerNotice(notice: notice, onIntent: onIntent)
            }
            if let problem = layout.quoteNotice {
                ChatComposerNotice(
                    notice: ChatNotice(id: "quote", kind: .agentState, title: problem.message, symbolName: "text.quote"),
                    identifier: "conversation.composer.quoteNotice",
                    onIntent: onIntent
                )
            }
            ForEach(state.notices) { notice in
                ChatComposerNotice(notice: notice, onIntent: onIntent)
            }
            if let status = turn.cancelStatus {
                Text(status)
                    .chatFont(.caption)
                    .foregroundStyle(.secondary)
            }
            timing
            // Dictation is local, so its lines are about this device: a
            // failure (a tap on the mic retries), or how the last one was done.
            if let notice = recordingNotice {
                ChatComposerNotice(
                    notice: notice, identifier: "conversation.composer.dictationNotice", onIntent: onIntent
                )
            }
        }
        .padding(.horizontal, ChatComposerMetrics.contentInset + Self.fieldTextInset)
    }

    /// When a tap would take effect, and why a drawn button is off.
    private var timing: some View {
        let layout = layout
        let said = [
            state.sendNotice?.title,
            layout.quoteNotice?.message,
            layout.blocksSlashCommand ? state.useCommands.disabledReason : nil,
        ].compactMap { $0 }
        return Group {
            if let hint = layout.timingHint {
                Text(hint)
                    .accessibilityIdentifier("conversation.composer.timingHint")
            }
            ForEach(layout.explanations(alreadySaid: said), id: \.self) { line in
                Text(line)
                    .accessibilityIdentifier("conversation.composer.reason")
            }
        }
        .chatFont(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        // Short enough to leave the buttons on screen; VoiceOver also hears
        // each reason from its button.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var recordingNotice: ChatNotice? {
        if case .unavailable(let reason) = state.recording.phase {
            return ChatNotice(id: "recording", kind: .unavailable, title: reason, symbolName: "mic.slash")
        }
        guard state.recording.phase != .notOffered else { return nil }
        return state.recording.notice.map {
            ChatNotice(id: "recording", kind: .information, title: $0, symbolName: "waveform")
        }
    }

    /// How far the field's text sits inside the content inset; the notices
    /// above the shell line up with it.
    private static let fieldTextInset: CGFloat = 4

    /// A bounded list in the input inset keeps suggestions above the keyboard
    /// and reserves transcript space for them. The field remains mounted.
    private var commandSuggestions: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(commandPicker.commands.enumerated()), id: \.offset) { _, command in
                    Button {
                        guard let text = commandPicker.inserting(command) else { return }
                        draft = text
                        focus.wrappedValue = true
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("/" + command.name).chatFont(.body, .medium)
                            if !command.description.isEmpty {
                                Text(command.description).chatFont(.caption).foregroundStyle(.secondary)
                            }
                            if let source = command.source, !source.isEmpty {
                                Text(source).chatFont(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, ChatComposerMetrics.contentInset + Self.fieldTextInset)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!commandPicker.canSelect)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(state.useCommands.disabledReason ?? "Inserts this command into your draft.")
                    .accessibilityIdentifier("conversation.composer.command." + command.name)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 220)
        .chatGlassShell(cornerRadius: 20)
        .accessibilityIdentifier("conversation.composer.commands")
    }

    // MARK: - The shell

    /// The glass container: staged files, the field, then the footer.
    private var shell: some View {
        VStack(alignment: .leading, spacing: ChatComposerMetrics.rowSpacing) {
            if let quote {
                ChatQuotePreview(quote: quote) {
                    quoteBinding?.wrappedValue = nil
                }
                .id(quote.id)
            }
            if !state.attachments.items.isEmpty || state.attachments.failure != nil {
                ChatAttachmentStrip(tray: state.attachments, onIntent: onIntent)
            }
            field
            footer
        }
        .padding(ChatComposerMetrics.contentInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chatGlassShell()
    }

    /// The top row. It has no fill of its own: the shell is its background.
    private var field: some View {
        ChatComposerField(
            text: $draft,
            isFocused: focus,
            placeholder: state.placeholder,
            isEditable: state.isEditable,
            acceptsFiles: state.attachments.pasting.isEnabled,
            onFiles: onFiles
        )
        .padding(.horizontal, Self.fieldTextInset)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The whole row is the target: a tap anywhere in it raises the
        // keyboard. Simultaneous, so cursor placement and selection inside
        // the text still work.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if state.isEditable { focus.wrappedValue = true } })
    }

    /// The bottom row, or the record bar in its place while dictation listens.
    /// It reaches out by the buttons' hit slop so their circles, not their
    /// 44pt targets, line up with the content inset.
    private var footer: some View {
        let layout = layout
        return ChatComposerFooterSlot(
            isRecording: layout.showsRecordBar,
            level: recordingLevel ?? { state.recording.level },
            stopRecording: { onIntent(.recording(.finish)) }
        ) {
            ChatComposerFooterRow {
                if offersMenu { moreMenu.layoutValue(key: ChatFooterLeading.self, value: true) }
                if layout.showsMic {
                    ChatMicButton(
                        phase: state.recording.phase,
                        isBusy: layout.micIsBusy,
                        isUnavailable: layout.micIsUnavailable,
                        canStart: state.isEditable,
                        onGesture: { onIntent(.recording($0)) }
                    )
                    .chatMicAnchor()
                }
                if layout.steer.isOffered {
                    steerButton(layout)
                }
                if layout.showsSend {
                    sendButton(layout)
                }
                if layout.showsStop {
                    stopButton
                }
            }
        }
        .padding(-ChatComposerMetrics.hitSlop)
    }

    // MARK: - The "+" menu

    private var offersFiles: Bool { state.attachments.picking.isOffered && !state.attachments.sources.isEmpty }
    private var menuActions: [ChatHostAction] { state.menu.filter(\.control.isOffered) }
    private var offersMenu: Bool { offersFiles || !menuActions.isEmpty }

    private var moreMenu: some View {
        Menu {
            // Attachments lead: they are about the message being written.
            if offersFiles {
                Section {
                    ForEach(state.attachments.sources, id: \.self) { source in
                        Button { onIntent(.pickFiles(from: source)) } label: { Self.label(for: source) }
                    }
                }
                .disabled(!state.attachments.picking.isEnabled)
            }
            ForEach(menuActions.filter { !$0.isDestructive }, content: menuButton)
            let destructive = menuActions.filter(\.isDestructive)
            if !destructive.isEmpty {
                Divider()
                ForEach(destructive, content: menuButton)
            }
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(ChatComposerFooterButtonStyle())
        // A menu label otherwise takes the accent color.
        .tint(.primary)
        .accessibilityLabel("More")
        .accessibilityIdentifier("conversation.composer.more")
    }

    private static func label(for source: ChatAttachmentSource) -> some View {
        switch source {
        case .photoLibrary: Label("Photo library", systemImage: "photo.on.rectangle")
        case .camera: Label("Take photo", systemImage: "camera")
        case .files: Label("File", systemImage: "doc")
        }
    }

    private func menuButton(_ action: ChatHostAction) -> some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            onIntent(.hostAction(id: action.id))
        } label: {
            if let symbol = action.symbolName {
                Label(action.title, systemImage: symbol)
            } else {
                Text(action.title)
            }
        }
        .disabled(!action.control.isEnabled)
        .accessibilityHint(action.control.disabledReason ?? action.hint ?? "")
    }

    // MARK: - Submitting

    private func steerButton(_ layout: ChatComposerLayout) -> some View {
        Button {
            if let intent = layout.steerIntent(for: message) { onIntent(intent) }
        } label: {
            Text("Steer").chatFont(.subheadline, .semibold)
        }
        .buttonStyle(ChatComposerFooterButtonStyle(labelled: true))
        .tint(colors.accent)
        .disabled(!layout.canSteer)
        .accessibilityHint(layout.steer.disabledReason ?? "Sends this message into the current turn.")
        .accessibilityIdentifier("conversation.composer.steer")
    }

    /// Reads as an arrow when it sends now, and says Queue when it waits.
    private func sendButton(_ layout: ChatComposerLayout) -> some View {
        Button {
            if let intent = layout.submitIntent(for: message) { onIntent(intent) }
        } label: {
            if state.isSubmitting {
                ProgressView()
            } else if layout.primaryAction.queues {
                Text("Queue").chatFont(.subheadline, .semibold)
            } else {
                Image(systemName: layout.sendSymbol)
            }
        }
        // Accent-filled only when a send would go through; otherwise the
        // subtle fill with a quiet glyph.
        .buttonStyle(ChatComposerFooterButtonStyle(
            prominent: layout.canSubmit, labelled: layout.primaryAction.queues
        ))
        .disabled(!layout.canSubmit)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: layout.canSubmit)
        .accessibilityLabel(layout.sendAccessibilityLabel(isUploading: state.isSubmitting))
        .accessibilityHint(
            layout.submitBlockedReason ?? state.sendNotice?.title ?? layout.quoteNotice?.message
                ?? layout.timingHint ?? ""
        )
        .accessibilityIdentifier("conversation.composer.send")
    }

    private var stopButton: some View {
        Button { onIntent(.cancelTurn(turnID: turn.turnID)) } label: {
            Image(systemName: "stop.fill")
        }
        .buttonStyle(ChatComposerFooterButtonStyle())
        .disabled(!turn.cancel.isEnabled)
        .accessibilityLabel("Stop current turn")
        .accessibilityHint(turn.cancel.disabledReason ?? "")
        .accessibilityIdentifier("conversation.stopTurn")
    }
}

/// One small line above the field. Agent states are quiet and informational;
/// only something that went wrong is drawn as a failure.
private struct ChatComposerNotice: View {
    let notice: ChatNotice
    var identifier = "conversation.composer.notice"
    let onIntent: (ChatIntent) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatFonts) private var fonts
    @Environment(\.chatColors) private var colors

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Group {
                Image(systemName: notice.symbol)
                text
                // More room at accessibility sizes, where two lines hold a few words.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 2)
            }
            .foregroundStyle(notice.kind == .failure ? AnyShapeStyle(colors.failure) : AnyShapeStyle(.secondary))
            Spacer(minLength: 0)
            ChatNoticeActions(notice: notice, onIntent: onIntent)
        }
        .chatFont(.caption)
        .accessibilityElement(children: notice.actions.isEmpty ? .combine : .contain)
        .accessibilityIdentifier(identifier)
    }

    private var text: Text {
        let title = Text(notice.title).font(fonts.font(ChatFontSpec(style: .caption, weight: .medium)))
        return notice.detail.map { title + Text(" · " + $0) } ?? title
    }
}
