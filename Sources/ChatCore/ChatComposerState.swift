import Foundation

/// Everything the composer shows apart from the draft, which the host app
/// owns and binds.
public struct ChatComposerState: Equatable, Sendable {
    public var placeholder: String
    /// Off while the host app is taking a message and the draft must not
    /// change under it.
    public var isEditable: Bool
    /// The host app is checking, uploading or sending the last submission.
    /// The primary button shows a spinner and nothing else is submitted.
    public var isSubmitting: Bool
    public var submit: ChatSubmitControl
    /// Why the primary button does not simply send.
    public var sendNotice: ChatNotice?
    /// Other quiet lines above the field, such as a nearly full message.
    public var notices: [ChatNotice]
    /// Slash commands the agent advertises. Never invented.
    public var commands: [ChatCommand]
    public var useCommands: ChatControl
    public var attachments: ChatAttachmentTray
    public var recording: ChatRecordingState
    /// Further items in the "+" menu, after the file sources.
    public var menu: [ChatHostAction]
    /// Whether a reader can quote the agent's replies into the next message,
    /// and how much. Off unless the host app turns it on.
    public var quoting: ChatQuoting

    public init(
        placeholder: String = "Message",
        isEditable: Bool = true,
        isSubmitting: Bool = false,
        submit: ChatSubmitControl = ChatSubmitControl(),
        sendNotice: ChatNotice? = nil,
        notices: [ChatNotice] = [],
        commands: [ChatCommand] = [],
        useCommands: ChatControl = .absent,
        attachments: ChatAttachmentTray = ChatAttachmentTray(),
        recording: ChatRecordingState = ChatRecordingState(),
        menu: [ChatHostAction] = [],
        quoting: ChatQuoting = ChatQuoting()
    ) {
        self.placeholder = placeholder
        self.isEditable = isEditable
        self.isSubmitting = isSubmitting
        self.submit = submit
        self.sendNotice = sendNotice
        self.notices = notices
        self.commands = commands
        self.useCommands = useCommands
        self.attachments = attachments
        self.recording = recording
        self.menu = menu
        self.quoting = quoting
    }
}

/// What the primary button does with a message, and whether it may.
public struct ChatSubmitControl: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// The message goes to the agent now.
        case send
        /// The host takes it now and holds it until the agent is ready.
        case queueOnHost
        /// The host cannot take it, so it waits on this device. Files never
        /// wait here: a message with any staged cannot be submitted.
        case queueOnDevice

        public var queues: Bool { self != .send }
    }

    public var mode: Mode
    /// Whether a message without files can be submitted.
    public var message: ChatControl
    /// Whether one with files can.
    public var files: ChatControl

    public init(mode: Mode = .send, message: ChatControl = .enabled, files: ChatControl = .enabled) {
        self.mode = mode
        self.message = message
        self.files = files
    }

    /// The host takes a message as things stand, whatever it then does.
    public var reachesHost: Bool { mode != .queueOnDevice && message.isEnabled }
}

// MARK: - Commands

public struct ChatCommand: Identifiable, Equatable, Sendable {
    /// Without the slash.
    public let name: String
    public var description: String
    /// Where it comes from, such as a plugin.
    public var source: String?
    public var id: String { name }

    public init(name: String, description: String = "", source: String? = nil) {
        self.name = name
        self.description = description
        self.source = source
    }
}

/// Suggestions come only from the live catalog. Once the person starts
/// command arguments, leave the draft alone and stop offering completions.
public struct ChatCommandPicker: Equatable, Sendable {
    public let commands: [ChatCommand]
    public let canSelect: Bool

    public init(draft: String, catalog: [ChatCommand], canSelect: Bool) {
        self.canSelect = canSelect
        guard draft.hasPrefix("/"), !draft.contains(where: { $0.isWhitespace }) else {
            commands = []
            return
        }
        let prefix = draft.dropFirst()
        commands = catalog.filter { $0.name.lowercased().hasPrefix(prefix.lowercased()) }
    }

    /// Re-check the current suggestions and availability on tap so a catalog
    /// disappearing or a turn starting cannot apply an outdated selection.
    public func inserting(_ command: ChatCommand) -> String? {
        guard canSelect, commands.contains(command) else { return nil }
        return "/" + command.name + " "
    }
}

// MARK: - Attachments

/// Files staged for the next message, and how more can be added.
public struct ChatAttachmentTray: Equatable, Sendable {
    public var items: [ChatAttachmentPreview]
    /// Where files can be picked from, in menu order. Empty offers none.
    public var sources: [ChatAttachmentSource]
    /// Whether picking works right now; off while files are uploading.
    public var picking: ChatControl
    /// Whether the field takes pasted and dropped files. Their contents are
    /// not display values, so ChatUI hands them over apart from the intents.
    public var pasting: ChatControl
    /// Why the last send with files did not go out.
    public var failure: String?

    public init(
        items: [ChatAttachmentPreview] = [],
        sources: [ChatAttachmentSource] = [],
        picking: ChatControl = .absent,
        pasting: ChatControl = .absent,
        failure: String? = nil
    ) {
        self.items = items
        self.sources = sources
        self.picking = picking
        self.pasting = pasting
        self.failure = failure
    }
}

public enum ChatAttachmentSource: Equatable, Hashable, Sendable {
    case photoLibrary
    case camera
    case files
}

/// A staged file as its chip shows it. ChatKit never holds the file itself.
public struct ChatAttachmentPreview: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case image
        case file
    }

    public enum Progress: Equatable, Sendable {
        case staged
        case uploading
        /// The host has it; sending again does not upload it again.
        case uploaded
    }

    public let id: String
    public var name: String
    public var kind: Kind
    /// A small encoded image, already reduced to chip size.
    public var thumbnail: Data?
    public var byteCount: Int?
    public var progress: Progress
    public var remove: ChatControl

    public init(
        id: String,
        name: String,
        kind: Kind,
        thumbnail: Data? = nil,
        byteCount: Int? = nil,
        progress: Progress = .staged,
        remove: ChatControl = .enabled
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.thumbnail = thumbnail
        self.byteCount = byteCount
        self.progress = progress
        self.remove = remove
    }
}

// MARK: - Recording

public enum ChatRecordingPhase: Equatable, Sendable {
    /// This build has no dictation: no mic at all.
    case notOffered
    case idle
    /// Permission or the microphone is being prepared; no audio yet.
    case preparing
    case listening
    /// Audio has stopped and the text is on its way.
    case transcribing
    /// The last attempt failed, and why. A tap on the mic tries again.
    case unavailable(String)
}

/// Dictation as the composer shows it. The host app maps its own service onto
/// this; the recorder and the transcript stay there.
public struct ChatRecordingState: Equatable, Sendable {
    public var phase: ChatRecordingPhase
    /// The input level while listening, 0...1. It changes many times a
    /// second, so a live one is better given to ChatUI as `recordingLevel`,
    /// which only the level meter reads.
    public var level: Double
    /// A quiet line about the last dictation, when there is something to say.
    public var notice: String?

    public init(phase: ChatRecordingPhase = .notOffered, level: Double = 0, notice: String? = nil) {
        self.phase = phase
        self.level = level
        self.notice = notice
    }
}
