import ChatCore
import ChatReplay
@_spi(ChatReplay) import ChatUI
import SwiftUI
import UIKit

/// Checks, through `ChatConversation` and real `UITextView`s, that a reader's
/// selection stays when the reply changes around it and is cleared when the
/// selected words themselves change.
///
/// Each case shows one reply, selects a phrase the way the edit menu would,
/// replaces the reply with an authoritative new snapshot, and inspects the
/// screen. A case runs in its own conversation, so nothing carries over.
///
///     -identityCheck              run every case, write a JSON report, show a summary
///     -identityCheckCopy          instead, pause on a growing fence for a UI test to tap Copy
///     -identityCheckExit          quit once the report is written
@MainActor
struct IdentityCheckOptions {
    var pausesForCopy: Bool
    var exits: Bool

    init?(_ arguments: [String]) {
        guard arguments.contains("-identityCheck") else { return nil }
        pausesForCopy = arguments.contains("-identityCheckCopy")
        exits = arguments.contains("-identityCheckExit")
    }
}

struct IdentityCase {
    enum Expect: String, Codable {
        /// The same text view still selects the same words and is still
        /// first responder.
        case kept
        /// Nothing anywhere is selected: the words changed, and the system
        /// must not keep the range over other text.
        case cleared
        /// The text was rebuilt in another size: its font changed.
        case restyled
    }

    let name: String
    let before: String
    let phrase: String
    let after: String
    let expect: Expect
    var size: DynamicTypeSize?
}

enum IdentityCases {
    static let opening = ChatReplayFixtures.opening
    static let phrase = ChatReplayFixtures.selectedPhrase

    static let all: [IdentityCase] = {
        var cases: [IdentityCase] = [
            .init(name: "insert-above", before: "Intro.\n\n" + opening + "Tail grows",
                  phrase: phrase, after: "Intro.\n\nInserted note.\n\n" + opening + "Tail grows more", expect: .kept),
            .init(name: "remove-above", before: "Removed soon.\n\n" + opening + "Tail.",
                  phrase: phrase, after: opening + "Tail. More", expect: .kept),
            .init(name: "duplicate-above", before: "Same.\n\n" + opening + "Same.\n\nTail",
                  phrase: phrase, after: "Same.\n\nSame.\n\n" + opening + "Same.\n\nTail more", expect: .kept),
            .init(name: "duplicate-of-selected", before: opening + "Tail",
                  phrase: phrase, after: opening + opening + "Tail more", expect: .kept),
            .init(name: "table-promotion-above", before: "Lead | in\n\n" + opening + "Tail",
                  phrase: phrase, after: "Lead | in\n--- | ---\nx | y\n\n" + opening + "Tail more", expect: .kept),
            .init(name: "table-promotion-below", before: opening + "A | B",
                  phrase: phrase, after: opening + "A | B\n--- | ---\n1 | 2", expect: .kept),
            .init(name: "growing-list", before: opening + "1. first item\n2. sec",
                  phrase: "first item", after: opening + "1. first item\n2. second\n   continuation\n3. third", expect: .kept),
            .init(name: "growing-nested-list", before: opening + "- outer item\n  - inner",
                  phrase: "outer item", after: opening + "- outer item\n  - inner more\n- next", expect: .kept),
            .init(name: "growing-fence", before: opening + "```swift\nlet first = 1\n",
                  phrase: "let first = 1",
                  after: opening + "```swift\nlet first = 1\n" + (2...40).map { "let v\($0) = \($0)\n" }.joined() + "```", expect: .kept),
            .init(name: "growing-paragraph", before: opening + "The tail paragraph grows",
                  phrase: "tail paragraph", after: opening + "The tail paragraph grows word by word.", expect: .kept),
            .init(name: "selected-paragraph-grows", before: opening,
                  phrase: phrase, after: String(opening.dropLast(2)) + " Then more arrives.", expect: .kept),
            .init(name: "truncation-below", before: opening + "Second.\n\nThird long paragraph",
                  phrase: phrase, after: opening + "Second.\n\nThird", expect: .kept),
            .init(name: "correction-below", before: ChatReplayFixtures.mixedText,
                  phrase: phrase, after: String(ChatReplayFixtures.correctedMixedText.dropLast(37)), expect: .kept),
            .init(name: "edited-selected-words", before: opening + "Tail",
                  phrase: phrase, after: "Keep the revised file until verification finishes.\n\nTail", expect: .cleared),
            .init(name: "edited-before-selection", before: opening + "Tail",
                  phrase: phrase, after: "Please keep the original file until verification finishes.\n\nTail", expect: .cleared),
            .init(name: "edited-list-item", before: opening + "1. first item\n2. second",
                  phrase: "first item", after: opening + "1. first entry\n2. second", expect: .cleared),
            .init(name: "edited-fence-above-selection", before: opening + "```\nlet a = 1\nlet b = 2\nlet c = 3\n```",
                  phrase: "let c = 3", after: opening + "```\nlet a = 10\nlet b = 2\nlet c = 3\n```", expect: .cleared),
            .init(name: "edited-selected-paragraph-replaced", before: opening + "Tail",
                  phrase: phrase, after: "Something else entirely.\n\nTail", expect: .cleared),
        ]
        cases.append(.init(name: "larger-text", before: opening + "Tail", phrase: phrase,
                           after: opening + "Tail", expect: .restyled, size: .accessibility2))
        return cases
    }()
}

struct IdentityCheckResult: Codable {
    let name: String
    let expected: IdentityCase.Expect
    let passed: Bool
    let detail: String
}

// MARK: - Screen

struct IdentityCheckScreen: View {
    @State private var model: IdentityCheckModel

    init(options: IdentityCheckOptions) {
        _model = State(initialValue: IdentityCheckModel(options: options))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(model.status)
                    .accessibilityIdentifier("replay.status")
                Spacer()
                Button("Continue") { model.resume() }
                    .accessibilityIdentifier("replay.continue")
            }
            .font(.system(size: 11))
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .padding(6)
            .background(.yellow.opacity(0.2))
            Text(model.result)
                .font(.system(size: 9))
                .lineLimit(3)
                .accessibilityIdentifier("replay.result")
            ChatConversation(
                snapshot: model.snapshot,
                draft: Binding(get: { model.draft }, set: { model.draft = $0 }),
                quote: Binding(get: { model.quote }, set: { model.quote = $0 }),
                onIntent: { _ in }
            )
            .environment(\.dynamicTypeSize, model.size)
        }
        .task { await model.start() }
    }
}

@MainActor
@Observable
final class IdentityCheckModel {
    let options: IdentityCheckOptions
    private(set) var snapshot: ChatSnapshot
    private(set) var status = "loading"
    private(set) var result = ""
    private(set) var size: DynamicTypeSize = .large
    var draft = ""
    var quote: ChatQuote?

    @ObservationIgnored private var continuation: CheckedContinuation<Void, Never>?

    init(options: IdentityCheckOptions) {
        self.options = options
        snapshot = Self.make("identity-start", "")
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    private func pause(_ label: String) async {
        status = "paused:" + label
        await withCheckedContinuation { continuation = $0 }
        status = "running"
    }

    func start() async {
        try? await Task.sleep(for: .seconds(1))
        status = "running"
        var results: [IdentityCheckResult] = []
        // The Copy check runs alone, so a UI test reaches it quickly.
        for (index, check) in IdentityCases.all.enumerated() where !options.pausesForCopy {
            results.append(await run(check, conversation: "identity-\(index)"))
        }
        var copy: [String: String] = [:]
        if options.pausesForCopy {
            copy = await copyCheck()
        }
        let passed = results.filter(\.passed).count
        let failed = results.filter { !$0.passed }.map(\.name)
        result = "identity \(passed)/\(results.count)" + (failed.isEmpty ? "" : " failed: " + failed.joined(separator: ","))
            + (copy.isEmpty ? "" : " copy " + (copy["equal"] ?? "?"))
        let path = write(results, copy: copy)
        status = "done"
        print("IDENTITY_REPORT \(path)")
        print("IDENTITY_SUMMARY \(result)")
        for result in results { print("IDENTITY_CASE \(result.name) \(result.passed ? "pass" : "FAIL") \(result.detail)") }
        if options.exits {
            try? await Task.sleep(for: .milliseconds(300))
            exit(0)
        }
    }

    // MARK: One case

    private func run(_ check: IdentityCase, conversation: String) async -> IdentityCheckResult {
        size = .large
        snapshot = Self.make(conversation, check.before)
        await settle()
        guard let view = Self.textView(containing: check.phrase) else {
            return .init(name: check.name, expected: check.expect, passed: false, detail: "phrase not found before")
        }
        let range = (view.text as NSString).range(of: check.phrase)
        _ = view.becomeFirstResponder()
        view.selectedRange = range
        let fontBefore = (view.attributedText.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)?.pointSize
        await settle()

        if let size = check.size { self.size = size }
        snapshot = Self.make(conversation, check.after)
        await settle()

        let selections = Self.textViews().filter { $0.selectedRange.length > 0 }
        let outcome: (Bool, String)
        switch check.expect {
        case .kept:
            if view.window == nil {
                outcome = (false, "the text view was replaced")
            } else if view.selectedRange != range {
                outcome = (false, "range \(view.selectedRange) instead of \(range)")
            } else if (view.text as NSString).substring(with: range) != check.phrase {
                outcome = (false, "the selected text changed")
            } else if !view.isFirstResponder {
                outcome = (false, "no longer first responder")
            } else if selections.count != 1 {
                outcome = (false, "\(selections.count) selections on screen")
            } else {
                outcome = (true, "same view, range and words")
            }
        case .cleared:
            if let moved = selections.first {
                let words = (moved.text as NSString).substring(with: moved.selectedRange)
                outcome = (false, "a selection remains over \"\(words)\"")
            } else {
                outcome = (true, view.window == nil ? "view replaced, nothing selected" : "same view, nothing selected")
            }
        case .restyled:
            let current = Self.textView(containing: check.phrase)
            let font = current.flatMap {
                ($0.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize
            }
            if let font, let fontBefore, font > fontBefore {
                let moved = selections.first.map { ($0.text as NSString).substring(with: $0.selectedRange) }
                outcome = (moved == nil || moved == check.phrase, "font \(fontBefore) to \(font), selection \(moved ?? "cleared")")
            } else {
                outcome = (false, "font \(String(describing: fontBefore)) to \(String(describing: font))")
            }
        }
        view.selectedTextRange = nil
        _ = view.resignFirstResponder()
        return .init(name: check.name, expected: check.expect, passed: outcome.0, detail: outcome.1)
    }

    // MARK: Copy

    /// Pauses with an open fence on screen for a UI test to tap Copy, which
    /// must say "Copied". Then pauses again, armed: the next Copy grows the
    /// fence in the same moment, and the test reads the label at once. It
    /// must say "Copy code", since the code it described has changed. Records
    /// whether each Copy took exactly the code then visible.
    private func copyCheck() async -> [String: String] {
        let conversation = "identity-copy"
        let first = IdentityCases.opening + "```swift\nlet first = 1\nlet second = 2\n"
        let grown = first + "let third = 3\n"
        var copies: [String] = []
        var grows = false
        snapshot = Self.make(conversation, first)
        ChatRenderProbe.copied = { [weak self] text in
            MainActor.assumeIsolated {
                guard let self else { return }
                copies.append(text)
                if grows {
                    grows = false
                    self.snapshot = Self.make(conversation, grown)
                }
            }
        }
        defer { ChatRenderProbe.copied = nil }
        await settle()
        await pause("copy")
        grows = true
        await pause("armed")
        await settle()
        await pause("copied-then-grew")
        let code = Self.code(in: first)
        let exact = copies.count == 2 && copies.allSatisfy { Array($0.utf8) == Array(code.utf8) }
        return ["equal": exact ? "exact" : "differs", "copies": "\(copies.count)", "codeBytes": "\(code.utf8.count)"]
    }

    private static func code(in text: String) -> String {
        ChatMarkdown.blocks(from: text).compactMap { block -> String? in
            if case .code(_, let code) = block { return code }
            return nil
        }.last ?? ""
    }

    // MARK: Screen helpers

    private func settle() async {
        for _ in 0..<3 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private static func textViews() -> [UITextView] {
        var found: [UITextView] = []
        func visit(_ view: UIView) {
            if let text = view as? UITextView, !text.isEditable { found.append(text) }
            view.subviews.forEach(visit)
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach(visit)
        }
        return found
    }

    private static func textView(containing phrase: String) -> UITextView? {
        let matches = textViews().filter { $0.text.contains(phrase) }
        return matches.count == 1 ? matches[0] : matches.first
    }

    private static func make(_ conversationID: String, _ text: String) -> ChatSnapshot {
        ChatSnapshot(
            conversationID: conversationID,
            phase: .working,
            turns: [ChatTurn(
                id: "identity-prompt",
                prompt: ChatMessage(id: "identity-prompt", role: .user, text: "Walk me through the migration."),
                entries: text.isEmpty ? [] : [.message(ChatMessage(id: "identity-reply", role: .assistant, text: text))],
                isNewest: true
            )],
            paging: ChatPaging(tailID: text.isEmpty ? "identity-prompt" : "identity-reply"),
            input: .composer(ChatComposerState(placeholder: "Message the agent"))
        )
    }

    private func write(_ results: [IdentityCheckResult], copy: [String: String]) -> String {
        struct Report: Codable {
            let revision: String
            let summary: String
            let cases: [IdentityCheckResult]
            let copy: [String: String]
        }
        let arguments = ProcessInfo.processInfo.arguments
        let revision = arguments.firstIndex(of: "-replayRevision").flatMap {
            $0 + 1 < arguments.count ? arguments[$0 + 1] : nil
        } ?? "unknown"
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("replay", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("identity-check_\(revision).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(Report(revision: revision, summary: result, cases: results, copy: copy)).write(to: url)
        return url.path
    }
}
