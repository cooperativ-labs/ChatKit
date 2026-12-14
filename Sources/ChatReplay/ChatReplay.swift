import Foundation

/// Deterministic streaming workloads for measuring how ChatKit draws a reply
/// that is still arriving.
///
/// Each workload is the exact text an agent's reply passes through, and the
/// time at which a host would hand each full snapshot of it to ChatKit. The
/// fixtures follow the coo:1503 implementation proposal: mixed Markdown paced
/// and in bursts, a long Swift fence, corrections, structural edits, a
/// conversation switch, loss of access, a stale result and a Unicode corpus.
///
/// Nothing here draws or depends on ChatCore. A host app replays the same
/// steps through its own mapping, so both apps and the gallery measure the
/// same input.
///
/// Every snapshot is authoritative and complete, as a host's are: a step
/// never carries a delta. Text is stored once per workload and each step
/// names a UTF-8 prefix of it, so a 500 KB fence does not become a thousand
/// copies before it is replayed. `text(of:)` materialises one when it is due.
public struct ChatReplayWorkload: Sendable {
    public let name: String
    /// What the workload exercises, in a sentence.
    public let summary: String
    /// The full texts that steps take prefixes of.
    public let sources: [String]
    public let steps: [ChatReplayStep]
    /// Whether each snapshot passes through Latch Hub's per-message cap
    /// before it is handed over, as both apps receive a long reply. A capped
    /// snapshot keeps the start and the end and omits the middle, so once a
    /// reply passes the cap every snapshot rewrites the text instead of
    /// extending it.
    public let isHubCapped: Bool

    public init(name: String, summary: String, sources: [String], steps: [ChatReplayStep], isHubCapped: Bool = false) {
        self.name = name
        self.summary = summary
        self.sources = sources
        self.steps = steps
        self.isHubCapped = isHubCapped
    }

    /// The text a snapshot step carries.
    public func text(of snapshot: ChatReplayStep.Snapshot) -> String {
        let source = sources[snapshot.source]
        let text = String(decoding: source.utf8.prefix(snapshot.utf8Count), as: UTF8.self)
        return isHubCapped ? ChatReplayHubCap.bounded(text) : text
    }

    /// The last snapshot, which every replay ends on exactly.
    public var finalSnapshot: ChatReplayStep.Snapshot? {
        steps.last { $0.snapshot != nil }?.snapshot
    }

    public var finalText: String? { finalSnapshot.map(text(of:)) }

    /// When the last step is due, from the start, in microseconds.
    public var duration: Int { steps.last?.time ?? 0 }

    public var snapshotCount: Int { steps.filter { $0.snapshot != nil }.count }

    /// Identifies the exact input: every source and every step. Recorded with
    /// each measurement so results are only compared over the same fixture.
    public var digest: String {
        var hash = ChatReplayDigest()
        hash.add(name)
        for source in sources { hash.add(source) }
        for step in steps { hash.add(step.description) }
        // Uncapped workloads keep the digests they were first pinned with.
        if isHubCapped { hash.add("hub-capped") }
        return hash.hex
    }
}

public struct ChatReplayStep: Equatable, Sendable, CustomStringConvertible {
    /// One authoritative snapshot of the replayed row's text.
    public struct Snapshot: Equatable, Sendable {
        /// Counts snapshots in this workload from 1. Two snapshots with the
        /// same text keep different generations.
        public let generation: Int
        /// Index into `ChatReplayWorkload.sources`.
        public let source: Int
        /// Length of the prefix, in UTF-8 bytes. Always on a Unicode scalar
        /// boundary; on a Character boundary unless the workload splits them.
        public let utf8Count: Int
        /// The conversation the row belongs to.
        public let conversationID: String
        /// The row's identifier, scoped to `conversationID`.
        public let rowID: String
    }

    public enum Event: Equatable, Sendable {
        case snapshot(Snapshot)
        /// A named moment to stop and check something, such as Copy.
        case checkpoint(String)
        /// The host lost access: the conversation becomes read-only and its
        /// rows go away.
        case loseAccess
        /// A result computed for an older generation arrives after newer
        /// snapshots. A renderer that works off the main actor must discard
        /// it; a synchronous one never produces it.
        case staleResult(generation: Int)
    }

    /// Microseconds from the start of the replay.
    public let time: Int
    public let event: Event

    public init(time: Int, event: Event) {
        self.time = time
        self.event = event
    }

    public var snapshot: Snapshot? {
        if case .snapshot(let snapshot) = event { return snapshot }
        return nil
    }

    public var description: String {
        switch event {
        case .snapshot(let s): "\(time) snapshot g\(s.generation) s\(s.source) \(s.utf8Count) \(s.conversationID)/\(s.rowID)"
        case .checkpoint(let name): "\(time) checkpoint \(name)"
        case .loseAccess: "\(time) loseAccess"
        case .staleResult(let generation): "\(time) stale g\(generation)"
        }
    }
}

/// Latch Hub's per-message cap, ported from `bounded_message_text` in
/// Latch's `crates/latch/src/conversation/connectors/jsonl/mod.rs` (Latch
/// 88a9e6e). A message over 16 KiB of UTF-8, or whose JSON string would
/// exceed 28 KiB, keeps its first and last halves of the allowance around
/// a marker; the allowance halves until the JSON fits.
public enum ChatReplayHubCap {
    public static let maxTextBytes = 16 * 1024
    public static let encodedTextBudget = 32 * 1024 - 4 * 1024
    public static let omitted = "\n\n[… middle omitted from chat …]\n\n"

    public static func bounded(_ text: String) -> String {
        let bytes = Array(text.utf8)
        if bytes.count <= maxTextBytes, jsonLength(bytes[...]) <= encodedTextBudget { return text }
        let marker = Array(omitted.utf8)
        var available = min(maxTextBytes, bytes.count) - marker.count
        while true {
            var prefixEnd = available / 2
            while isContinuation(bytes, prefixEnd) { prefixEnd -= 1 }
            var suffixStart = bytes.count - (available - prefixEnd)
            while isContinuation(bytes, suffixStart) { suffixStart += 1 }
            let shortened = Array(bytes[..<prefixEnd]) + marker + Array(bytes[suffixStart...])
            if jsonLength(shortened[...]) <= encodedTextBudget {
                return String(decoding: shortened, as: UTF8.self)
            }
            available /= 2
        }
    }

    private static func isContinuation(_ bytes: [UInt8], _ index: Int) -> Bool {
        index > 0 && index < bytes.count && bytes[index] & 0xC0 == 0x80
    }

    /// The length serde_json gives the text as a JSON string, quotes included.
    static func jsonLength(_ bytes: ArraySlice<UInt8>) -> Int {
        var length = 2
        for byte in bytes {
            switch byte {
            case 0x22, 0x5C, 0x08, 0x0C, 0x0A, 0x0D, 0x09: length += 2
            case 0x00..<0x20: length += 6
            default: length += 1
            }
        }
        return length
    }
}

/// FNV-1a over UTF-8, for naming a fixture revision. Not for security.
public struct ChatReplayDigest: Sendable {
    private var value: UInt64 = 0xcbf2_9ce4_8422_2325

    public init() {}

    public mutating func add(_ text: String) {
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        // Separates "ab","c" from "a","bc".
        value ^= 0xff
        value = value &* 0x0000_0100_0000_01b3
    }

    public var hex: String { String(format: "%016llx", value) }
}

// MARK: - Fixtures

public enum ChatReplayFixtures {
    /// Host activity snapshots for the progressive disclosure implementation.
    /// These are replay inputs and expected observations only; they do not
    /// decide how a host groups or renders activity.
    public struct ActivityTool: Equatable, Sendable {
        public let id: String
        public let agent: String?
        public let status: Status

        public enum Status: Equatable, Sendable {
            case running, succeeded, failed, cancelled, other(String)
        }

        public init(_ id: String, agent: String? = nil, status: Status) {
            self.id = id
            self.agent = agent
            self.status = status
        }
    }

    public struct ActivityExpectation: Equatable, Sendable {
        public let total: Int
        public let running: Int
        public let succeeded: Int
        public let failed: Int
        public let cancelled: Int
        public let other: Int
        public let failedIDs: [String]

        public init(total: Int, running: Int, succeeded: Int, failed: Int, cancelled: Int, other: Int, failedIDs: [String]) {
            self.total = total
            self.running = running
            self.succeeded = succeeded
            self.failed = failed
            self.cancelled = cancelled
            self.other = other
            self.failedIDs = failedIDs
        }
    }

    public struct ActivitySnapshot: Equatable, Sendable {
        public let name: String
        /// Ordered transcript members. Prose and request markers deliberately
        /// remain in the sequence so a consumer can assert they were retained.
        public let members: [String]
        public let tools: [ActivityTool]
        public let expected: ActivityExpectation
        public let hasNestedRequest: Bool

        public init(name: String, members: [String], tools: [ActivityTool], expected: ActivityExpectation, hasNestedRequest: Bool = false) {
            self.name = name
            self.members = members
            self.tools = tools
            self.expected = expected
            self.hasNestedRequest = hasNestedRequest
        }
    }

    /// Progressive activity states, with stable tool IDs across authoritative
    /// corrections. A new-ID retry remains a distinct operation.
    public static let progressiveActivity: [ActivitySnapshot] = {
        let run = ActivityTool.Status.running
        let ok = ActivityTool.Status.succeeded
        let bad = ActivityTool.Status.failed
        let unknown = ActivityTool.Status.other("paused_by_host")
        func snapshot(_ name: String, _ tools: [ActivityTool], _ members: [String], request: Bool = false) -> ActivitySnapshot {
            let failed = tools.filter { $0.status == bad }.map(\.id)
            return ActivitySnapshot(name: name, members: members, tools: tools,
                expected: ActivityExpectation(total: tools.count,
                    running: tools.filter { $0.status == run }.count,
                    succeeded: tools.filter { $0.status == ok }.count,
                    failed: failed.count,
                    cancelled: tools.filter { $0.status == .cancelled }.count,
                    other: tools.filter { if case .other = $0.status { true } else { false } }.count,
                    failedIDs: failed), hasNestedRequest: request)
        }
        let parallel = [ActivityTool("research-1", agent: "Research", status: run), ActivityTool("verify-1", agent: "Verify", status: run)]
        let mixed = [ActivityTool("research-1", agent: "Research", status: bad), ActivityTool("research-2", agent: "Research", status: run), ActivityTool("verify-1", agent: "Verify", status: ok)]
        let corrected = [ActivityTool("research-1", agent: "Research", status: ok), ActivityTool("research-2", agent: "Research", status: run), ActivityTool("verify-1", agent: "Verify", status: ok)]
        let retried = [ActivityTool("research-1", agent: "Research", status: bad), ActivityTool("research-retry-1", agent: "Research", status: ok), ActivityTool("verify-1", agent: "Verify", status: ok)]
        let settled = [ActivityTool("research-1", agent: "Research", status: ok), ActivityTool("research-2", agent: "Research", status: ok), ActivityTool("verify-1", agent: "Verify", status: ok)]
        let cancelled = [ActivityTool("cancelled-1", agent: "Cancel", status: .cancelled)]
        let large = (1...500).map { ActivityTool(String(format: "bulk-%03d", $0), status: ok) }
        return [
            snapshot("parallel-running", parallel, ["agent:Research", "agent:Verify"]),
            snapshot("mixed-failure-and-request", mixed, ["agent:Research", "prose:Research found a mismatch", "agent:Verify", "request:verify-approval"], request: true),
            snapshot("same-id-correction", corrected, ["agent:Research", "prose:Correction received", "agent:Verify"]),
            snapshot("new-id-retry", retried, ["agent:Research", "prose:Retry started", "agent:Verify"]),
            snapshot("settled", settled, ["agent:Research", "prose:All checks finished", "agent:Verify"]),
            snapshot("cancelled", cancelled, ["agent:Cancel"]),
            snapshot("unknown-status", [ActivityTool("unknown-1", status: unknown), ActivityTool("unknown-2", status: ok), ActivityTool("unknown-3", status: ok)], ["run:unknown"]),
            snapshot("five-hundred-calls", large, ["run:bulk"]),
        ]
    }()

    /// The sentence a reader selects while the rest of the reply grows.
    public static let openingSentence = "Keep the original file until verification finishes."
    /// The phrase the reader selects in it.
    public static let selectedPhrase = "original file"
    /// The opening paragraph and the two line feeds after it.
    public static let opening = openingSentence + "\n\n"

    public static let conversationID = "replay"
    public static let switchedConversationID = "replay-switched"
    public static let rowID = "replay-reply"

    /// One unit of the mixed workload, N written with three digits.
    public static func mixedUnit(_ n: Int) -> String {
        let number = String(format: "%03d", n)
        return "## Step \(number)\n\n"
            + "Read **this** and [help](https://example.org).\n\n"
            + "A | B\n--- | ---\n\(number) | value\n\n"
            + "1. first\n2. second\n   continuation\n\n"
    }

    /// The opening followed by units 001 to 100.
    public static let mixedText = opening + (1...100).map(mixedUnit).joined()

    /// The mixed text with the first table value corrected, as an
    /// authoritative replacement would send it.
    public static let correctedMixedText: String = {
        let wrong = "001 | value"
        let range = mixedText.range(of: wrong)!
        return mixedText.replacingCharacters(in: range, with: "001 | VALUE")
    }()

    /// Lines in the long fence's body.
    public static let fenceLineCount = 4096
    /// The one line that is much longer than the rest, counted from 1.
    public static let longFenceLine = 2048

    /// The opening and a Swift fence of 4,096 lines, each a tab, 120 x and
    /// two spaces, except line 2,048, which is 8,192 x. Every body line ends
    /// in a line feed; the fence is not closed.
    public static func fenceBody(lineEnding: String = "\n") -> String {
        let ordinary = "\t" + String(repeating: "x", count: 120) + "  " + lineEnding
        let long = String(repeating: "x", count: 8192) + lineEnding
        var text = (opening.replacingOccurrences(of: "\n", with: lineEnding)) + "```swift" + lineEnding
        text.reserveCapacity(text.utf8.count + ordinary.utf8.count * fenceLineCount + long.utf8.count)
        for line in 1...fenceLineCount {
            text += line == longFenceLine ? long : ordinary
        }
        return text
    }

    /// The code a reader copies from the finished fence: every body line,
    /// joined by line feeds, with no trailing line break.
    public static func fenceCode() -> String {
        let ordinary = "\t" + String(repeating: "x", count: 120) + "  "
        let long = String(repeating: "x", count: 8192)
        return (1...fenceLineCount).map { $0 == longFenceLine ? long : ordinary }.joined(separator: "\n")
    }

    /// Rows in the large table.
    public static let largeTableRowCount = 400

    /// One row of the large table: six cells with emphasis, inline code and
    /// a link, as a reply listing files or results would send them.
    public static func largeTableRow(_ n: Int) -> String {
        let id = String(format: "%03d", n)
        return "| \(id) | `Sources/Module\(n % 7)/File\(id).swift` | **ok** | \(n * 37 % 1000) ms | [log](https://example.org/\(id)) | note \(id) |\n"
    }

    /// The opening and a six-column table of 400 rows, then a closing
    /// paragraph.
    public static let largeTableText: String = opening
        + "| # | File | Result | Time | Log | Note |\n|---|---|---|---:|---|---|\n"
        + (1...largeTableRowCount).map(largeTableRow).joined()
        + "\nAll rows checked.\n"

    /// Short cases replayed at every boundary.
    public static let corpus: [(name: String, text: String)] = [
        ("emoji", "Ship it 🚀 when 👩‍👩‍👧‍👦 agree 🇨🇦🇯🇵 and 👍🏽.\n\n- 🧪 tests\n- ✅ done"),
        ("combining", "Cafe\u{301} and nai\u{308}ve, Z\u{335}\u{30d}a\u{336}\u{344}l\u{337}\u{311}g\u{334}\u{308}o\u{335}\u{301}, ﷺ and ئ."),
        ("nested-lists", "1. first\n   - inner **bold**\n     - deeper `code`\n2. second\n\n- bullet\n  continued lazily\n\n  resumed"),
        ("incomplete-link", "See [the guide](https://example.org/a b) and [half](https://exa and <https://example.org> then `tick"),
        ("image", "Before ![a diagram](https://example.org/diagram.png) after ![](https://example.org/x.png) and [![nested](https://example.org/n.png)](https://example.org)."),
        ("literal-html", "<img src=\"https://example.org/x.png\" onerror=\"alert(1)\">\n\n<script>alert('x')</script> and <b>bold?</b> &amp; &lt;"),
        ("table-promotion", "Name | Value\n--- | ---\n`a|b` | 1\nlast | 2\n\nafter"),
        ("crlf", "First line\r\nsecond line\r\n\r\n```\r\ncode\r\n```\r\n\r\n- item\r\n"),
        ("schemes", "[ok](https://example.org) [mail](mailto:a@example.org) [js](javascript:alert(1)) [file](file:///etc/passwd) [tel](tel:123)"),
    ]

    // MARK: Workloads

    public static let workloadNames = [
        "mixed-paced", "mixed-burst", "fence-closed", "fence-open", "fence-crlf", "fence-crlf-split",
        "mixed-correction", "structure-edits", "conversation-switch", "access-loss", "stale-result",
        "corpus-characters", "corpus-scalars", "table-large",
        "fence-closed-capped", "table-large-capped",
    ]

    public static func workload(named name: String) -> ChatReplayWorkload? {
        switch name {
        case "mixed-paced": mixedPaced()
        case "mixed-burst": mixedBurst()
        case "fence-closed": fence(name: name, lineEnding: "\n", closes: true, splitsScalars: false)
        case "fence-open": fence(name: name, lineEnding: "\n", closes: false, splitsScalars: false)
        case "fence-crlf": fence(name: name, lineEnding: "\r\n", closes: true, splitsScalars: false)
        case "fence-crlf-split": fence(name: name, lineEnding: "\r\n", closes: true, splitsScalars: true)
        case "mixed-correction": mixedCorrection()
        case "structure-edits": structureEdits()
        case "conversation-switch": conversationSwitch()
        case "access-loss": accessLoss()
        case "stale-result": staleResult()
        case "corpus-characters": corpus(name: name, scalars: false)
        case "corpus-scalars": corpus(name: name, scalars: true)
        case "table-large": largeTable()
        case "fence-closed-capped": hubCapped(fence(name: "fence-closed", lineEnding: "\n", closes: true, splitsScalars: false))
        case "table-large-capped": hubCapped(largeTable())
        default: nil
        }
    }

    /// Cumulative prefixes, 48 Characters every 200 ms.
    public static func mixedPaced() -> ChatReplayWorkload {
        var builder = Builder()
        let source = builder.add(mixedText)
        builder.grow(source, by: 48, every: 200_000)
        return builder.workload(
            name: "mixed-paced",
            summary: "The opening and 100 mixed units, 48 Characters every 200 ms."
        )
    }

    /// Bursts of ten 4-Character updates 2 ms apart, every 100 ms.
    public static func mixedBurst() -> ChatReplayWorkload {
        var builder = Builder()
        let source = builder.add(mixedText)
        let ends = Builder.characterBoundaries(mixedText, every: 4)
        for (index, end) in ends.enumerated() {
            let burst = index / 10, within = index % 10
            builder.snapshot(source, end, at: burst * 100_000 + within * 2_000)
        }
        return builder.workload(
            name: "mixed-burst",
            summary: "The mixed text in bursts of ten 4-Character updates 2 ms apart, every 100 ms."
        )
    }

    /// The long fence, 512 Characters (or Unicode scalars) every 16 ms, a
    /// 1 s pause, then each closing backtick on its own.
    public static func fence(name: String, lineEnding: String, closes: Bool, splitsScalars: Bool) -> ChatReplayWorkload {
        var builder = Builder()
        let body = fenceBody(lineEnding: lineEnding)
        let full = closes ? body + "```" : body
        let source = builder.add(full)
        let bodyBytes = body.utf8.count
        let ends = splitsScalars
            ? Builder.scalarBoundaries(body, every: 512)
            : Builder.characterBoundaries(body, every: 512)
        var time = 0
        for end in ends {
            builder.snapshot(source, end, at: time)
            time += 16_000
        }
        // While the fence is still open, Copy takes the code seen so far.
        builder.checkpoint("copy-open", at: time)
        time += 1_000_000
        if closes {
            for backticks in 1...3 {
                builder.snapshot(source, bodyBytes + backticks, at: time)
                time += 16_000
            }
            builder.checkpoint("copy-closed", at: time)
        }
        let unit = splitsScalars ? "Unicode scalars" : "Characters"
        let ending = lineEnding == "\n" ? "LF" : "CRLF"
        return builder.workload(
            name: name,
            summary: "A \(fenceLineCount)-line Swift fence with \(ending) line endings, 512 \(unit) every 16 ms, "
                + (closes ? "a 1 s pause, then each closing backtick separately." : "left open after a 1 s pause.")
        )
    }

    /// Paced growth to half length, the same snapshot again, the first value
    /// rewritten to VALUE at equal length, 37 Characters truncated, then
    /// growth resumed from the corrected text.
    public static func mixedCorrection() -> ChatReplayWorkload {
        var builder = Builder()
        let original = builder.add(mixedText)
        let corrected = builder.add(correctedMixedText)
        let ends = Builder.characterBoundaries(mixedText, every: 48)
        let half = mixedText.utf8.count / 2
        var time = 0
        var reached = 0
        for end in ends where end <= half || reached < half {
            builder.snapshot(original, end, at: time)
            reached = end
            time += 200_000
        }
        // The same snapshot again, as a reconnect would resend it.
        builder.snapshot(original, reached, at: time)
        time += 200_000
        // The first value corrected: same length, different bytes.
        builder.snapshot(corrected, reached, at: time)
        time += 200_000
        // Then 37 Characters fewer.
        let truncated = Builder.utf8Offset(correctedMixedText, droppingCharacters: 37, from: reached)
        builder.snapshot(corrected, truncated, at: time)
        time += 200_000
        // Growth resumes from the corrected text.
        for end in Builder.characterBoundaries(correctedMixedText, every: 48) where end > truncated {
            builder.snapshot(corrected, end, at: time)
            time += 200_000
        }
        return builder.workload(
            name: "mixed-correction",
            summary: "Half the mixed text, a repeat, an equal-length correction to VALUE, 37 Characters truncated, then growth resumed."
        )
    }

    /// A paragraph inserted before the first table, then a paragraph
    /// duplicated, each as a full replacement while the reply grows.
    public static func structureEdits() -> ChatReplayWorkload {
        var builder = Builder()
        let base = opening + (1...12).map(mixedUnit).joined()
        let inserted = base.replacingOccurrences(
            of: "Read **this** and [help](https://example.org).\n\nA | B\n--- | ---\n001",
            with: "Read **this** and [help](https://example.org).\n\nInserted before the table.\n\nA | B\n--- | ---\n001"
        )
        let duplicated = inserted.replacingOccurrences(
            of: "## Step 002\n\nRead **this** and [help](https://example.org).\n\n",
            with: "## Step 002\n\nRead **this** and [help](https://example.org).\n\nRead **this** and [help](https://example.org).\n\n"
        )
        let sources = [base, inserted, duplicated].map { builder.add($0) }
        let unitBytes = mixedUnit(1).utf8.count
        var time = 0
        // Three units arrive.
        let firstStop = opening.utf8.count + unitBytes * 3
        for end in Builder.characterBoundaries(base, every: 48) where end <= firstStop {
            builder.snapshot(sources[0], end, at: time)
            time += 200_000
        }
        // A block appears before the table the reader can see.
        let insertedStop = firstStop + "Inserted before the table.\n\n".utf8.count
        builder.snapshot(sources[1], insertedStop, at: time)
        time += 200_000
        // A paragraph appears twice.
        let duplicatedStop = insertedStop + "Read **this** and [help](https://example.org).\n\n".utf8.count
        builder.snapshot(sources[2], duplicatedStop, at: time)
        time += 200_000
        for end in Builder.characterBoundaries(duplicated, every: 48) where end > duplicatedStop {
            builder.snapshot(sources[2], end, at: time)
            time += 200_000
        }
        return builder.workload(
            name: "structure-edits",
            summary: "Twelve mixed units with a block inserted before the first table and a duplicated paragraph mid-stream."
        )
    }

    /// Growth in one conversation, then the same row ID in another one with
    /// different text.
    public static func conversationSwitch() -> ChatReplayWorkload {
        var builder = Builder()
        let first = builder.add(opening + (1...6).map(mixedUnit).joined())
        let secondText = "A different conversation.\n\n" + (50...55).map(mixedUnit).joined()
        let second = builder.add(secondText, conversationID: switchedConversationID)
        var time = 0
        let firstEnds = Builder.characterBoundaries(builder.sources[first], every: 48)
        for end in firstEnds.prefix(firstEnds.count / 2) {
            builder.snapshot(first, end, at: time)
            time += 200_000
        }
        for end in Builder.characterBoundaries(secondText, every: 48) {
            builder.snapshot(second, end, at: time)
            time += 200_000
        }
        return builder.workload(
            name: "conversation-switch",
            summary: "Half of one reply, then the same row ID in another conversation growing different text."
        )
    }

    /// The long fence grows, then access is lost while it is still arriving.
    public static func accessLoss() -> ChatReplayWorkload {
        var builder = Builder()
        let body = fenceBody()
        let source = builder.add(body)
        let ends = Builder.characterBoundaries(body, every: 512)
        var time = 0
        for end in ends.prefix(ends.count / 2) {
            builder.snapshot(source, end, at: time)
            time += 16_000
        }
        builder.loseAccess(at: time)
        return builder.workload(
            name: "access-loss",
            summary: "Half the long fence at 512 Characters every 16 ms, then access is lost mid-stream."
        )
    }

    /// Paced mixed growth with a result for an older generation delivered
    /// after each tenth snapshot.
    public static func staleResult() -> ChatReplayWorkload {
        var builder = Builder()
        let source = builder.add(opening + (1...20).map(mixedUnit).joined())
        var time = 0
        var generation = 0
        for end in Builder.characterBoundaries(builder.sources[source], every: 48) {
            builder.snapshot(source, end, at: time)
            generation += 1
            if generation % 10 == 0 {
                builder.stale(generation: generation - 5, at: time + 1_000)
            }
            time += 200_000
        }
        return builder.workload(
            name: "stale-result",
            summary: "Twenty mixed units, 48 Characters every 200 ms, with a result for generation N-5 after every tenth snapshot."
        )
    }

    /// Each corpus case as its own row, at every Character (or Unicode
    /// scalar) boundary, 16 ms apart.
    public static func corpus(name: String, scalars: Bool) -> ChatReplayWorkload {
        var builder = Builder()
        var time = 0
        for (index, item) in corpus.enumerated() {
            let source = builder.add(item.text, rowID: "corpus-\(index)-\(item.name)")
            let ends = scalars
                ? Builder.scalarBoundaries(item.text, every: 1)
                : Builder.characterBoundaries(item.text, every: 1)
            for end in ends {
                builder.snapshot(source, end, at: time)
                time += 16_000
            }
        }
        return builder.workload(
            name: name,
            summary: "\(corpus.count) short cases, each its own row, at every \(scalars ? "Unicode scalar" : "Character") boundary, 16 ms apart."
        )
    }

    /// The large table, 256 Characters every 16 ms.
    public static func largeTable() -> ChatReplayWorkload {
        var builder = Builder()
        let source = builder.add(largeTableText)
        var time = 0
        for end in Builder.characterBoundaries(largeTableText, every: 256) {
            builder.snapshot(source, end, at: time)
            time += 16_000
        }
        return builder.workload(
            name: "table-large",
            summary: "A six-column table of \(largeTableRowCount) rows with inline code, emphasis and links, 256 Characters every 16 ms."
        )
    }

    /// `workload` as an app receives it through Latch Hub: every snapshot
    /// passed through `ChatReplayHubCap`.
    public static func hubCapped(_ workload: ChatReplayWorkload) -> ChatReplayWorkload {
        ChatReplayWorkload(
            name: workload.name + "-capped",
            summary: workload.summary + " Each snapshot capped as Latch Hub caps it (16 KiB, middle omitted).",
            sources: workload.sources,
            steps: workload.steps,
            isHubCapped: true
        )
    }

    // MARK: Building

    struct Builder {
        private(set) var sources: [String] = []
        private var scopes: [(conversationID: String, rowID: String)] = []
        private var steps: [ChatReplayStep] = []
        private var generation = 0

        mutating func add(_ text: String, conversationID: String = ChatReplayFixtures.conversationID, rowID: String = ChatReplayFixtures.rowID) -> Int {
            sources.append(text)
            scopes.append((conversationID, rowID))
            return sources.count - 1
        }

        mutating func snapshot(_ source: Int, _ utf8Count: Int, at time: Int) {
            generation += 1
            let scope = scopes[source]
            steps.append(ChatReplayStep(time: time, event: .snapshot(.init(
                generation: generation, source: source, utf8Count: utf8Count,
                conversationID: scope.conversationID, rowID: scope.rowID
            ))))
        }

        mutating func grow(_ source: Int, by characters: Int, every interval: Int) {
            var time = 0
            for end in Self.characterBoundaries(sources[source], every: characters) {
                snapshot(source, end, at: time)
                time += interval
            }
        }

        mutating func checkpoint(_ name: String, at time: Int) {
            steps.append(ChatReplayStep(time: time, event: .checkpoint(name)))
        }

        mutating func loseAccess(at time: Int) {
            steps.append(ChatReplayStep(time: time, event: .loseAccess))
        }

        mutating func stale(generation: Int, at time: Int) {
            steps.append(ChatReplayStep(time: time, event: .staleResult(generation: generation)))
        }

        func workload(name: String, summary: String) -> ChatReplayWorkload {
            ChatReplayWorkload(name: name, summary: summary, sources: sources, steps: steps)
        }

        /// UTF-8 offsets after every `count` Characters, ending exactly at
        /// the end of the text.
        static func characterBoundaries(_ text: String, every count: Int) -> [Int] {
            var ends: [Int] = []
            var bytes = 0, characters = 0
            for character in text {
                bytes += character.utf8.count
                characters += 1
                if characters % count == 0 { ends.append(bytes) }
            }
            if ends.last != bytes, bytes > 0 { ends.append(bytes) }
            return ends
        }

        /// UTF-8 offsets after every `count` Unicode scalars, which may fall
        /// inside a Character such as CRLF or an emoji sequence.
        static func scalarBoundaries(_ text: String, every count: Int) -> [Int] {
            var ends: [Int] = []
            var bytes = 0, scalars = 0
            for scalar in text.unicodeScalars {
                bytes += String(scalar).utf8.count
                scalars += 1
                if scalars % count == 0 { ends.append(bytes) }
            }
            if ends.last != bytes, bytes > 0 { ends.append(bytes) }
            return ends
        }

        /// The UTF-8 offset `characters` Characters before `end`.
        static func utf8Offset(_ text: String, droppingCharacters characters: Int, from end: Int) -> Int {
            let prefix = String(decoding: text.utf8.prefix(end), as: UTF8.self)
            return prefix.dropLast(characters).utf8.count
        }
    }
}

// MARK: - Playing

/// Walks a workload against a clock the caller supplies, so the same steps
/// come out in the same order however late the caller wakes.
public struct ChatReplayCursor: Sendable {
    public let workload: ChatReplayWorkload
    private var index = 0

    public init(_ workload: ChatReplayWorkload) {
        self.workload = workload
    }

    public var isFinished: Bool { index >= workload.steps.count }

    /// When the next step is due, in microseconds from the start.
    public var nextTime: Int? { isFinished ? nil : workload.steps[index].time }

    /// Every step due by `elapsed` that has not been returned, in order. A
    /// checkpoint ends the batch, so the caller can stop there before
    /// anything after it is applied.
    public mutating func due(at elapsed: Int) -> [ChatReplayStep] {
        var batch: [ChatReplayStep] = []
        while index < workload.steps.count, workload.steps[index].time <= elapsed {
            let step = workload.steps[index]
            batch.append(step)
            index += 1
            if case .checkpoint = step.event { break }
        }
        return batch
    }
}

// MARK: - Statistics

public enum ChatReplayStats {
    /// Nearest-rank percentile of `values`, 0 when there are none.
    public static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    /// Count, total, p50, p95, p99 and max, in the values' own unit.
    public struct Summary: Codable, Equatable, Sendable {
        public var count: Int
        public var total: Double
        public var p50: Double
        public var p95: Double
        public var p99: Double
        public var max: Double

        public init(_ values: [Double]) {
            count = values.count
            total = values.reduce(0, +)
            p50 = ChatReplayStats.percentile(values, 0.50)
            p95 = ChatReplayStats.percentile(values, 0.95)
            p99 = ChatReplayStats.percentile(values, 0.99)
            max = values.max() ?? 0
        }
    }
}
