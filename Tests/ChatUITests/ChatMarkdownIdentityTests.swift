import ChatCore
import ChatReplay
import XCTest
@_spi(ChatReplay) @testable import ChatUI

/// A block keeps its identifier, and so its view and the reader's selection
/// in it, for as long as it is the same block: through growth, corrections
/// and changes elsewhere in the reply.
final class ChatMarkdownIdentityTests: XCTestCase {
    private typealias F = ChatReplayFixtures
    private let opening = ChatReplayFixtures.opening

    /// Each update's identifiers, with the blocks they name.
    private func ids(_ identity: ChatMarkdownIdentity, _ text: String) -> [Int] {
        identity.update(text).map(\.id)
    }

    private func id(of block: ChatMarkdown.Block, in identity: ChatMarkdownIdentity, _ text: String) -> Int? {
        let entries = identity.update(text)
        let matches = entries.filter { ChatMarkdownIdentity.identical($0.block, block) }
        XCTAssertEqual(matches.count, 1, "exactly one \(block)")
        return matches.first?.id
    }

    private var openingBlock: ChatMarkdown.Block { .paragraph(F.openingSentence) }

    // MARK: Growth

    func testEveryPrefixOfTheMixedReplyKeepsTheOpeningAndEveryFinishedBlock() {
        let identity = ChatMarkdownIdentity()
        var previous: [ChatMarkdownIdentity.Entry] = []
        for end in stride(from: 1, through: F.mixedText.utf8.count, by: 7) + [F.mixedText.utf8.count] {
            let text = String(decoding: F.mixedText.utf8.prefix(end), as: UTF8.self)
            let entries = identity.update(text)
            XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "identifiers are unique at \(end)")
            // Every block but the last two (one may have just changed kind)
            // that was already there is the same block with the same id.
            for (old, new) in zip(previous.dropLast(2), entries) {
                XCTAssertEqual(old.id, new.id, "at \(end)")
            }
            previous = entries
        }
        XCTAssertEqual(previous.first?.id, 0, "the opening kept the first identifier throughout")
    }

    func testAGrowingListKeepsItsIdentifierAsItemsAndContinuationsArrive() {
        let identity = ChatMarkdownIdentity()
        let steps = ["1. first", "1. first\n2. sec", "1. first\n2. second", "1. first\n2. second\n   continuation",
                     "1. first\n2. second\n   continuation\n\n3. third", "1. first\n2. second\n   continuation\n\n3. third\n   - nested"]
        let first = ids(identity, opening + steps[0])
        for step in steps.dropFirst() {
            let now = ids(identity, opening + step)
            XCTAssertEqual(now, first, step)
        }
    }

    func testAPartialFenceIsOneBlockFromItsOpenerAndAChangeOfKindStartsAnother() {
        let identity = ChatMarkdownIdentity()
        _ = identity.update(opening + "``")
        let paragraph = identity.entries[1].id
        _ = identity.update(opening + "```")
        let fence = identity.entries[1].id
        XCTAssertNotEqual(fence, paragraph, "backticks that became a fence are a new block")
        for tail in ["```sw", "```swift", "```swift\n", "```swift\nlet a", "```swift\nlet a = 1\n`", "```swift\nlet a = 1\n``",
                     "```swift\nlet a = 1\n```", "```swift\nlet a = 1\n```\n"] {
            XCTAssertEqual(ids(identity, opening + tail), [0, fence], tail)
        }
        _ = identity.update(opening + "```swift\nlet a = 1\n```\n\nAfter.")
        XCTAssertEqual(identity.entries.map(\.id).prefix(2), [0, fence])
    }

    func testAPipeLineThatBecomesATableIsANewBlockAndTheParagraphAboveKeepsItsIdentifier() {
        let identity = ChatMarkdownIdentity()
        XCTAssertEqual(ids(identity, opening + "A | B"), [0, 1])
        XCTAssertEqual(ids(identity, opening + "A | B\n-"), [0, 2], "promoted on the separator's first dash")
        XCTAssertEqual(ids(identity, opening + "A | B\n--- | ---\n1 | 2"), [0, 2], "and grows in place")

        // A pipe line inside a paragraph splits it: the paragraph keeps its
        // place, the table is new.
        let lead = ChatMarkdownIdentity()
        XCTAssertEqual(ids(lead, "Lead in\nA | B"), [0])
        XCTAssertEqual(ids(lead, "Lead in\nA | B\n---"), [0, 1])
        XCTAssertEqual(lead.entries[0].block, .paragraph("Lead in"))
    }

    // MARK: Corrections

    func testAnEditedBlockKeepsItsIdentifierAndTheBlocksAroundItKeepTheirs() {
        let identity = ChatMarkdownIdentity()
        let before = ids(identity, F.mixedText)
        let after = ids(identity, F.correctedMixedText)
        XCTAssertEqual(after, before, "the corrected table is the same table")
        XCTAssertEqual(identity.entries[3].block, .table(header: ["A", "B"], rows: [["001", "VALUE"]]))
    }

    func testTruncationKeepsWhatRemainsAndRemovesTheRest() {
        let identity = ChatMarkdownIdentity()
        let text = opening + "Second paragraph.\n\nThird paragraph is long."
        let before = ids(identity, text)
        XCTAssertEqual(ids(identity, String(text.dropLast(10))), before, "the shortened paragraph is the same block")
        XCTAssertEqual(ids(identity, opening + "Second para"), Array(before.prefix(2)))
        // A block removed above the one being read leaves it alone.
        let read = ChatMarkdownIdentity()
        let both = ids(read, "Removed soon.\n\n" + opening + "Tail.")
        XCTAssertEqual(ids(read, opening + "Tail."), Array(both.suffix(2)))
    }

    func testAResentIdenticalSnapshotChangesNothingAndParsesNothing() {
        let identity = ChatMarkdownIdentity()
        let first = identity.update(F.mixedText)
        var parses = 0
        ChatRenderProbe.sink = { if $0.stage == .parse { parses += 1 } }
        defer { ChatRenderProbe.sink = nil }
        XCTAssertEqual(identity.update(String(F.mixedText)).map(\.id), first.map(\.id))
        XCTAssertEqual(parses, 0)
    }

    func testOnlyTheExactBytesCountAsUnchanged() {
        // "é" composed and decomposed are equal Swift strings but different
        // bytes; a correction between them is a change to that block.
        let identity = ChatMarkdownIdentity()
        _ = identity.update("Caf\u{e9}\n\nNext.")
        let entries = identity.update("Cafe\u{301}\n\nNext.")
        XCTAssertEqual(entries[0].block, .paragraph("Cafe\u{301}"))
        XCTAssertTrue(ChatMarkdownIdentity.identical(entries[0].block, .paragraph("Cafe\u{301}")))
        XCTAssertFalse(ChatMarkdownIdentity.identical(entries[0].block, .paragraph("Caf\u{e9}")))
        XCTAssertFalse(ChatMarkdownView(text: "Caf\u{e9}") == ChatMarkdownView(text: "Cafe\u{301}"))
    }

    // MARK: Insertion and duplicates

    func testABlockInsertedAboveTheReaderDoesNotTakeItsIdentifier() {
        let identity = ChatMarkdownIdentity()
        let selected = id(of: openingBlock, in: identity, "Intro.\n\n" + opening + "Tail grows")
        XCTAssertEqual(id(of: openingBlock, in: identity, "Intro.\n\nInserted note.\n\n" + opening + "Tail grows more"), selected)
        XCTAssertEqual(id(of: openingBlock, in: identity, "Inserted first.\n\nIntro.\n\nInserted note.\n\n" + opening + "Tail grows more still"), selected)
        // While a table and a list still grow beneath it.
        let text = "Top.\n\n" + opening + F.mixedUnit(1) + F.mixedUnit(2)
        let mixed = ChatMarkdownIdentity()
        let before = id(of: openingBlock, in: mixed, String(text.dropLast(20)))
        XCTAssertEqual(id(of: openingBlock, in: mixed, "A new first line.\n\n" + text), before)
    }

    func testTheStructureEditsWorkloadKeepsTheOpeningAndEveryUnchangedBlock() throws {
        let workload = try XCTUnwrap(F.workload(named: "structure-edits"))
        let identity = ChatMarkdownIdentity()
        var openingID: Int?
        var previous: [ChatMarkdownIdentity.Entry] = []
        for step in workload.steps {
            guard let snapshot = step.snapshot else { continue }
            let entries = identity.update(workload.text(of: snapshot))
            XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
            let opening = entries.first { ChatMarkdownIdentity.identical($0.block, openingBlock) }?.id
            if openingID == nil { openingID = opening }
            XCTAssertEqual(opening, openingID, "generation \(snapshot.generation)")
            // Every block whose content is unique in both snapshots keeps
            // its identifier.
            for old in previous where previous.filter({ ChatMarkdownIdentity.identical($0.block, old.block) }).count == 1 {
                let now = entries.filter { ChatMarkdownIdentity.identical($0.block, old.block) }
                if now.count == 1 { XCTAssertEqual(now[0].id, old.id, "generation \(snapshot.generation): \(old.block)") }
            }
            previous = entries
        }
    }

    func testAnAmbiguousDuplicateGetsANewIdentifierAndTheOriginalKeepsItsOwn() {
        let identity = ChatMarkdownIdentity()
        let before = ids(identity, opening + "Same.\n\nTail")
        // The reader's paragraph, then a duplicate of it, then the rest.
        let after = ids(identity, opening + opening + "Same.\n\nTail more")
        XCTAssertEqual(after[0], before[0], "the first copy is the one that was there")
        XCTAssertFalse(before.contains(after[1]), "the duplicate is new")
        XCTAssertEqual(after[2], before[1])
        XCTAssertEqual(after[3], before[2], "the growing tail")

        // Duplicates around a block inserted above the reader: the unique
        // opening is matched; the repeated paragraphs are matched only in
        // place.
        let repeated = ChatMarkdownIdentity()
        let old = ids(repeated, "Same.\n\n" + opening + "Same.\n\nTail")
        let new = ids(repeated, "Same.\n\nSame.\n\n" + opening + "Same.\n\nTail more")
        XCTAssertEqual(new[2], old[1], "the opening")
        XCTAssertEqual(new[0], old[0])
        XCTAssertFalse(old.contains(new[1]), "the inserted copy is new")
        XCTAssertEqual(new[3], old[2])
        XCTAssertEqual(new[4], old[3])
    }

    func testIdentifiersAreNeverReused() {
        let identity = ChatMarkdownIdentity()
        var seen = Set<Int>()
        var shown = Set<Int>()
        for text in ["A.", "B.", "A.\n\nB.", "C.", "A.", "- x", "A."] {
            let now = Set(ids(identity, text))
            XCTAssertTrue(now.subtracting(shown).isDisjoint(with: seen), "a new block never takes an old identifier: \(text)")
            seen.formUnion(now)
            shown = now
        }
    }

    // MARK: Every workload

    func testEveryWorkloadKeepsTheOpeningAndUniqueIdentifiersAndEndsOnTheOneShotBlocks() throws {
        for name in F.workloadNames {
            let workload = try XCTUnwrap(F.workload(named: name))
            var identities: [String: ChatMarkdownIdentity] = [:]
            var openings: [String: Int] = [:]
            var last: [String: String] = [:]
            // The long fences are sampled: every 20th snapshot and the last
            // five, which close the fence one backtick at a time.
            let sampled = name.hasPrefix("fence") || name == "access-loss"
            let count = workload.snapshotCount
            for step in workload.steps {
                guard let snapshot = step.snapshot else { continue }
                if sampled, snapshot.generation % 20 != 0, snapshot.generation <= count - 5 { continue }
                // One identity per conversation and row, as the view's state is.
                let scope = snapshot.conversationID + "/" + snapshot.rowID
                let identity = identities[scope, default: ChatMarkdownIdentity()]
                identities[scope] = identity
                let text = workload.text(of: snapshot)
                let entries = identity.update(text)
                last[scope] = text
                XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "\(name) g\(snapshot.generation)")
                if let opening = entries.first(where: { ChatMarkdownIdentity.identical($0.block, openingBlock) }) {
                    if let known = openings[scope] {
                        XCTAssertEqual(opening.id, known, "\(name) g\(snapshot.generation)")
                    } else {
                        openings[scope] = opening.id
                    }
                }
            }
            for (scope, text) in last {
                XCTAssertEqual(identities[scope]?.entries.map(\.block), ChatMarkdown.blocks(from: text), "\(name) \(scope)")
            }
        }
    }

    // MARK: Inline reuse

    func testInlineResultsAreReusedWhileTheirTextIsUnchanged() {
        let identity = ChatMarkdownIdentity()
        var inlined: [String] = []
        ChatRenderProbe.sink = { if $0.stage == .inline { inlined.append("\($0.size)") } }
        defer { ChatRenderProbe.sink = nil }
        _ = identity.update("1. first **one**\n2. sec")
        _ = identity.inline("first **one**")
        _ = identity.inline("sec")
        XCTAssertEqual(inlined.count, 2)
        _ = identity.update("1. first **one**\n2. second")
        _ = identity.inline("first **one**")
        _ = identity.inline("second")
        XCTAssertEqual(inlined.count, 3, "only the changed item is formatted again")
        XCTAssertEqual(identity.inline("first **one**"), ChatMarkdown.inline("first **one**"))
        // Exact bytes: composed and decomposed forms are formatted separately.
        XCTAssertEqual(String(identity.inline("Cafe\u{301}").characters).unicodeScalars.count, 5)
        XCTAssertEqual(String(identity.inline("Caf\u{e9}").characters).unicodeScalars.count, 4)
    }
}
