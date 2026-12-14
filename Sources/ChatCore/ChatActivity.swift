import Foundation

public enum ChatToolStatus: Equatable, Sendable {
    case running
    case succeeded
    case failed
    /// A status this version does not know. Treated as settled: an unknown
    /// value must not keep an activity line spinning forever.
    case other(String)

    public var isRunning: Bool { self == .running }
}

public struct ChatTool: Identifiable, Equatable, Sendable {
    public let id: String
    /// The name the agent calls it by; `descriptor` is what to show.
    public var name: String
    public var summary: String
    public var status: ChatToolStatus

    public init(id: String, name: String, summary: String = "", status: ChatToolStatus) {
        self.id = id
        self.name = name
        self.summary = summary
        self.status = status
    }

    public var descriptor: ChatToolDescriptor { ChatToolCatalog.descriptor(for: name) }
}

/// A run of tool calls presented as one disclosure. Failed calls are statuses
/// inside the run, not separate messages.
public struct ChatActivityGroup: Identifiable, Equatable, Sendable {
    /// The first call's identifier, so the group keeps its identity as calls
    /// are added to it.
    public let id: String
    public var tools: [ChatTool]

    public init(id: String, tools: [ChatTool]) {
        self.id = id
        self.tools = tools
    }

    public var isRunning: Bool { tools.contains { $0.status.isRunning } }

    /// The newest call still running: what the one live activity line names.
    public var runningTool: ChatTool? { tools.last { $0.status.isRunning } }

    public var failedCount: Int { tools.filter { $0.status == .failed }.count }

    /// One concise line: the live call while the run is active, a count once
    /// it has settled.
    public var summary: String {
        if let running = runningTool { return "Running \(running.descriptor.title)" }
        let count = tools.count == 1 ? "Ran 1 tool" : "Ran \(tools.count) tools"
        let failed = failedCount
        return failed == 0 ? count : "\(count), \(failed) failed"
    }
}

/// Display facts for one projected scope. A child agent's tools contribute
/// once to its parent's tally, in the order provided by the host.
package struct ChatActivityTally: Equatable {
    package private(set) var running = 0
    package private(set) var succeeded = 0
    package private(set) var failed = 0
    package private(set) var other = 0

    package var total: Int { running + succeeded + failed + other }

    package init(tools: [ChatTool]) {
        for tool in tools { count(tool) }
    }

    package init(events: [ChatAgentEvent]) {
        count(events)
    }

    private mutating func count(_ events: [ChatAgentEvent]) {
        for event in events {
            if case .tool(let tool) = event.content { count(tool) }
            count(event.children)
        }
    }

    /// Omit the separate failure count from the visual string when it is
    /// rendered as its own button. The disclosure still speaks both counts.
    package func labels(loaded: Bool, includesFailures: Bool = true) -> [String] {
        guard total > 0 else { return [] }
        var labels: [String] = []
        if running > 0 || loaded {
            labels.append("\(total)\(loaded ? " loaded" : "") \(total == 1 ? "operation" : "operations")")
        }
        if running > 0 { labels.append("\(running) running") }
        if running == 0, succeeded > 0 { labels.append("\(succeeded) completed") }
        if includesFailures, failed > 0 { labels.append("\(failed) failed") }
        if other > 0 { labels.append("\(other) unknown") }
        return labels
    }

    package struct Failure: Identifiable {
        package let id: String
        package let tool: ChatTool
        package let agentPath: [String]
    }

    package static func failures(in events: [ChatAgentEvent]) -> [Failure] {
        var failures: [Failure] = []
        visit(events, path: []) { event, path in
            if case .tool(let tool) = event.content, tool.status == .failed {
                failures.append(Failure(id: event.id, tool: tool, agentPath: path))
            }
        }
        return failures
    }

    private mutating func count(_ tool: ChatTool) {
        switch tool.status {
        case .running: running += 1
        case .succeeded: succeeded += 1
        case .failed: failed += 1
        case .other: other += 1
        }
    }

    private static func visit(
        _ events: [ChatAgentEvent], path: [String],
        _ body: (ChatAgentEvent, [String]) -> Void
    ) {
        for event in events {
            body(event, path)
            guard !event.children.isEmpty else { continue }
            if case .subagent(let agent) = event.content {
                visit(event.children, path: path + [agent.displayName], body)
            } else {
                visit(event.children, path: path, body)
            }
        }
    }
}

package extension ChatToolStatus {
    var displayLabel: String {
        switch self {
        case .running: "Running"
        case .succeeded: "Completed"
        case .failed: "Failed"
        case .other(let value): value.isEmpty ? "Unknown" : value
        }
    }
}

/// How far along a step, subagent or other piece of agent work is.
public struct ChatProgress: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        case running
        case succeeded
        /// Failed or cancelled.
        case failed
    }

    /// Picks the symbol.
    public var state: State
    /// The host's own word for it, such as "In Progress".
    public var label: String

    public init(_ state: State, label: String) {
        self.state = state
        self.label = label
    }
}

/// Something the agent reported that is neither a message nor a tool run.
/// A subagent's own events nest inside it.
public struct ChatAgentEvent: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case subagent(ChatSubagent)
        case checklist(ChatChecklist)
        case reasoning(String)
        case notice(ChatAgentNotice)
        case fileChange(ChatFileChange)
        // The rest only appear inside a subagent, where a message, a tool
        // call or a settled request is a line rather than a row of its own.
        case message(ChatMessage)
        case tool(ChatTool)
        case request(ChatNestedRequest)
        /// Something this version cannot present; the text says so.
        case placeholder(String)
    }

    public let id: String
    public var content: Content
    public var children: [ChatAgentEvent]

    public init(id: String, content: Content, children: [ChatAgentEvent] = []) {
        self.id = id
        self.content = content
        self.children = children
    }

    public func contains(_ itemID: String) -> Bool {
        if id == itemID { return true }
        if case .tool(let tool) = content, tool.id == itemID { return true }
        return children.contains { $0.contains(itemID) }
    }
}

public struct ChatSubagent: Equatable, Sendable {
    /// What kind of agent it is; empty reads as "Subagent".
    public var name: String
    public var progress: ChatProgress
    public var summary: String

    public init(name: String, progress: ChatProgress, summary: String = "") {
        self.name = name
        self.progress = progress
        self.summary = summary
    }

    package var displayName: String { name.isEmpty ? "Subagent" : name }
}

/// A plan or a task list.
public struct ChatChecklist: Equatable, Sendable {
    public struct Step: Identifiable, Equatable, Sendable {
        public let id: String
        public var title: String
        public var progress: ChatProgress

        public init(id: String, title: String, progress: ChatProgress) {
            self.id = id
            self.title = title
            self.progress = progress
        }
    }

    public var title: String
    public var steps: [Step]

    public init(title: String, steps: [Step]) {
        self.title = title
        self.steps = steps
    }
}

/// A line the agent's harness put in the transcript, such as a model change.
public struct ChatAgentNotice: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case information
        /// A rate limit, a billing error, a failed API call.
        case problem
        case modelChange
        case compaction
    }

    public var kind: Kind
    /// Names the kind for VoiceOver, such as "Rate Limit".
    public var label: String
    public var text: String

    public init(kind: Kind, label: String, text: String) {
        self.kind = kind
        self.label = label
        self.text = text
    }
}

public struct ChatFileChange: Equatable, Sendable {
    public var path: String
    public var summary: String?
    public var diff: String?

    public init(path: String, summary: String? = nil, diff: String? = nil) {
        self.path = path
        self.summary = summary
        self.diff = diff
    }
}

/// A request a subagent made, as one line of its history.
public struct ChatNestedRequest: Equatable, Sendable {
    public var prompt: String
    public var outcome: String

    public init(prompt: String, outcome: String) {
        self.prompt = prompt
        self.outcome = outcome
    }
}
