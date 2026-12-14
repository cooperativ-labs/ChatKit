import ChatCore
import ChatReplay
import CryptoKit
import XCTest

/// The replay fixtures are exactly the proposal's workloads, replay the same
/// way every time, and end on the exact final text.
final class ChatReplayTests: XCTestCase {
    private typealias F = ChatReplayFixtures

    private func workload(_ name: String) throws -> ChatReplayWorkload {
        try XCTUnwrap(F.workload(named: name), name)
    }

    func testProgressiveActivityFixtureIDsOrderingAndCounts() throws {
        let states = F.progressiveActivity
        XCTAssertEqual(states.map(\.name), [
            "parallel-running", "mixed-failure-and-request", "same-id-correction",
            "new-id-retry", "settled", "cancelled", "unknown-status", "five-hundred-calls",
        ])
        let expected: [(Int, Int, Int, Int, Int, Int, [String], [String])] = [
            (2, 2, 0, 0, 0, 0, [], ["research-1", "verify-1"]),
            (3, 1, 1, 1, 0, 0, ["research-1"], ["research-1", "research-2", "verify-1"]),
            (3, 1, 2, 0, 0, 0, [], ["research-1", "research-2", "verify-1"]),
            (3, 0, 2, 1, 0, 0, ["research-1"], ["research-1", "research-retry-1", "verify-1"]),
            (3, 0, 3, 0, 0, 0, [], ["research-1", "research-2", "verify-1"]),
            (1, 0, 0, 0, 1, 0, [], ["cancelled-1"]),
            (3, 0, 2, 0, 0, 1, [], ["unknown-1", "unknown-2", "unknown-3"]),
            (500, 0, 500, 0, 0, 0, [], (1...500).map { String(format: "bulk-%03d", $0) }),
        ]
        for (state, counts) in zip(states, expected) {
            XCTAssertEqual(state.expected, .init(total: counts.0, running: counts.1, succeeded: counts.2, failed: counts.3, cancelled: counts.4, other: counts.5, failedIDs: counts.6), state.name)
            XCTAssertEqual(state.tools.map(\.id), counts.7, "stable ID order: \(state.name)")
        }
        XCTAssertEqual(states[1].members, ["agent:Research", "prose:Research found a mismatch", "agent:Verify", "request:verify-approval"])
        XCTAssertTrue(states[1].hasNestedRequest)
        XCTAssertEqual(states[1].tools.filter { $0.id == "research-1" }.count, 1)
        XCTAssertNotEqual(states[1].tools[0].id, states[3].tools[1].id, "a retry with a new ID remains distinct")
        XCTAssertEqual(states[2].tools[0].id, states[1].tools[0].id, "same-ID correction updates the original operation")
        XCTAssertEqual(states[7].tools.first?.id, "bulk-001")
        XCTAssertEqual(states[7].tools.last?.id, "bulk-500")
    }

    // MARK: Fixture text

    func testTheMixedUnitIsTheProposalsUnit() {
        XCTAssertEqual(F.opening, "Keep the original file until verification finishes.\n\n")
        XCTAssertEqual(
            F.mixedUnit(7),
            "## Step 007\n\nRead **this** and [help](https://example.org).\n\nA | B\n--- | ---\n007 | value\n\n1. first\n2. second\n   continuation\n\n"
        )
        XCTAssertTrue(F.mixedText.hasPrefix(F.opening + "## Step 001\n\n"))
        XCTAssertTrue(F.mixedText.hasSuffix("## Step 100\n\nRead **this** and [help](https://example.org).\n\nA | B\n--- | ---\n100 | value\n\n1. first\n2. second\n   continuation\n\n"))
        XCTAssertEqual(F.mixedText.components(separatedBy: "## Step ").count - 1, 100)
    }

    func testTheMixedTextParsesToAParagraphAndFourBlocksPerUnit() {
        let blocks = ChatMarkdown.blocks(from: F.mixedText)
        XCTAssertEqual(blocks.count, 1 + 100 * 4)
        XCTAssertEqual(blocks.first, .paragraph(F.openingSentence))
        XCTAssertEqual(blocks[1], .heading(level: 2, text: "Step 001"))
        XCTAssertEqual(blocks[2], .paragraph("Read **this** and [help](https://example.org)."))
        XCTAssertEqual(blocks[3], .table(header: ["A", "B"], rows: [["001", "value"]]))
        XCTAssertEqual(blocks[4], .list([
            .init(depth: 0, marker: "1.", text: "first"),
            .init(depth: 0, marker: "2.", text: "second\ncontinuation"),
        ]))
    }

    func testTheLongFenceHasTheProposalsLines() {
        let body = F.fenceBody()
        let lines = body.components(separatedBy: "\n")
        // Opening sentence, blank, opener, 4,096 body lines, and the empty
        // remainder after the last line feed.
        XCTAssertEqual(lines.count, 3 + 4096 + 1)
        XCTAssertEqual(lines[2], "```swift")
        XCTAssertEqual(lines[3], "\t" + String(repeating: "x", count: 120) + "  ")
        XCTAssertEqual(lines[2 + 2048], String(repeating: "x", count: 8192))
        XCTAssertEqual(lines[2 + 2047], lines[3])
        XCTAssertEqual(lines.last, "")
        let crlf = F.fenceBody(lineEnding: "\r\n")
        XCTAssertEqual(crlf.replacingOccurrences(of: "\r\n", with: "\n"), body)
    }

    /// Pins the exact input. A deliberate fixture change updates these, and
    /// results recorded under the old digests are not compared with new ones.
    func testFixtureDigestsArePinned() throws {
        let digests = try Dictionary(uniqueKeysWithValues: F.workloadNames.map { ($0, try workload($0).digest) })
        XCTAssertEqual(digests, Self.pinnedDigests)
    }

    static let pinnedDigests: [String: String] = [
        "mixed-paced": "b9938e29bf4b20a4",
        "mixed-burst": "8cc1719951bb72e5",
        "fence-closed": "303b497dac41768f",
        "fence-open": "2737e9477b45b4a1",
        "fence-crlf": "452eec8b36df766e",
        "fence-crlf-split": "9a806a046b3d76f5",
        "mixed-correction": "8e619e0d7c7a8485",
        "structure-edits": "b9e19cf00de13693",
        "conversation-switch": "3a94fb2c462f47d0",
        "access-loss": "ef6e79a1b71f5750",
        "stale-result": "b0dc80acb52568e8",
        "corpus-characters": "b8dde555fb129c75",
        "corpus-scalars": "51400fb7616a5b45",
        "table-large": "8dd8cfc82823777f",
        "fence-closed-capped": "7ed3c065aa20fb15",
        "table-large-capped": "86da32cb2812d305",
    ]

    // MARK: Hub cap

    /// Text within the cap passes unchanged; text over it keeps 16 KiB: the
    /// first half, the marker and the last half, on scalar boundaries.
    func testTheHubCapKeepsTheEndsOfALongMessage() {
        XCTAssertEqual(ChatReplayHubCap.bounded("short"), "short")
        let exact = String(repeating: "a", count: ChatReplayHubCap.maxTextBytes)
        XCTAssertEqual(ChatReplayHubCap.bounded(exact), exact)
        let long = String(repeating: "é", count: 10_000) + "END"
        let capped = ChatReplayHubCap.bounded(long)
        XCTAssertLessThanOrEqual(capped.utf8.count, ChatReplayHubCap.maxTextBytes)
        XCTAssertTrue(capped.contains(ChatReplayHubCap.omitted))
        XCTAssertTrue(capped.hasPrefix("éé"))
        XCTAssertTrue(capped.hasSuffix("éEND"))
        XCTAssertFalse(capped.unicodeScalars.contains("\u{FFFD}"))
        // A text whose JSON form is too large (every byte escaped) halves.
        let controls = String(repeating: "\u{01}", count: 6_000)
        let bounded = ChatReplayHubCap.bounded(controls)
        XCTAssertLessThanOrEqual(bounded.utf8.count * 6, ChatReplayHubCap.encodedTextBudget + 200)
    }

    /// Byte-for-byte the text the hosts' mock Hub sent in coo:1503.z2hg and
    /// ns07 (their Python port), for the capped fence's final snapshot.
    func testTheCappedFenceEndsOnTheHubsText() throws {
        let workload = try self.workload("fence-closed-capped")
        let final = try XCTUnwrap(workload.finalText)
        XCTAssertEqual(final.utf8.count, 16_384)
        let sha = SHA256.hash(data: Data(final.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(sha, "e8812b29265993699c910e6f0018f94b7cad640b2234cf21301fe77ffc68b742")
        XCTAssertTrue(final.hasPrefix(F.opening + "```swift\n"))
        XCTAssertTrue(final.hasSuffix("  \n```"))
        XCTAssertEqual(final, ChatReplayHubCap.bounded(F.fenceBody() + "```"))
        // Past the cap, snapshots rewrite the text rather than extend it.
        let texts = workload.steps.compactMap(\.snapshot).map(workload.text(of:))
        let rewrites = zip(texts, texts.dropFirst()).filter { !$1.utf8.starts(with: $0.utf8) }.count
        XCTAssertGreaterThan(rewrites, texts.count / 2)
    }

    /// The large table ends as the opening, one six-column table of 400 rows
    /// and a closing paragraph, and is a table from its separator on.
    func testTheLargeTableIsOneTableOfFourHundredRows() throws {
        let workload = try workload("table-large")
        XCTAssertEqual(workload.finalText, F.largeTableText)
        let blocks = ChatMarkdown.blocks(from: F.largeTableText)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.first, .paragraph(F.openingSentence))
        guard case .table(let header, let rows) = blocks[1] else { return XCTFail("a table") }
        XCTAssertEqual(header, ["#", "File", "Result", "Time", "Log", "Note"])
        XCTAssertEqual(rows.count, F.largeTableRowCount)
        XCTAssertTrue(rows.allSatisfy { $0.count == 6 })
        XCTAssertEqual(rows[0], ["001", "`Sources/Module1/File001.swift`", "**ok**", "37 ms", "[log](https://example.org/001)", "note 001"])
        XCTAssertEqual(blocks.last, .paragraph("All rows checked."))
        // 256 Characters every 16 ms.
        let snapshots = workload.steps.compactMap(\.snapshot)
        XCTAssertEqual(snapshots.count, (F.largeTableText.count + 255) / 256)
        XCTAssertEqual(workload.steps.last?.time, (snapshots.count - 1) * 16_000)
    }

    // MARK: Every workload

    func testEveryWorkloadIsOrderedAndEndsOnItsExactFinalText() throws {
        for name in F.workloadNames {
            let workload = try self.workload(name)
            XCTAssertFalse(workload.steps.isEmpty, name)
            XCTAssertEqual(workload.steps.map(\.time), workload.steps.map(\.time).sorted(), "\(name): time runs forward")
            let generations = workload.steps.compactMap(\.snapshot?.generation)
            XCTAssertEqual(generations, Array(1...generations.count), "\(name): one generation per snapshot")
            for step in workload.steps {
                guard let snapshot = step.snapshot else { continue }
                // A prefix of its source that ends on a Unicode scalar boundary.
                let source = workload.sources[snapshot.source]
                XCTAssertLessThanOrEqual(snapshot.utf8Count, source.utf8.count, "\(name) g\(snapshot.generation)")
                let end = source.utf8.index(source.startIndex, offsetBy: snapshot.utf8Count)
                XCTAssertNotNil(end.samePosition(in: source.unicodeScalars), "\(name) g\(snapshot.generation): on a scalar boundary")
            }
        }
        XCTAssertEqual(try workload("mixed-paced").finalText, F.mixedText)
        XCTAssertEqual(try workload("mixed-burst").finalText, F.mixedText)
        XCTAssertEqual(try workload("fence-closed").finalText, F.fenceBody() + "```")
        XCTAssertEqual(try workload("fence-open").finalText, F.fenceBody())
        XCTAssertEqual(try workload("fence-crlf").finalText, F.fenceBody(lineEnding: "\r\n") + "```")
        XCTAssertEqual(try workload("fence-crlf-split").finalText, F.fenceBody(lineEnding: "\r\n") + "```")
        XCTAssertEqual(try workload("mixed-correction").finalText, F.correctedMixedText)
        XCTAssertEqual(try workload("table-large-capped").finalText, ChatReplayHubCap.bounded(F.largeTableText))
    }

    func testPacedReplayAdds48CharactersEvery200Milliseconds() throws {
        let workload = try self.workload("mixed-paced")
        let texts = workload.steps.compactMap(\.snapshot).map(workload.text(of:))
        XCTAssertEqual(texts.count, Int((Double(F.mixedText.count) / 48).rounded(.up)))
        for (index, text) in texts.dropLast().enumerated() {
            XCTAssertEqual(text.count, 48 * (index + 1))
        }
        XCTAssertEqual(workload.steps.map(\.time), (0..<texts.count).map { $0 * 200_000 })
    }

    func testBurstsAreTenUpdates2MillisecondsApartEvery100Milliseconds() throws {
        let workload = try self.workload("mixed-burst")
        let times = workload.steps.map(\.time)
        XCTAssertEqual(Array(times.prefix(12)), [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 100, 102].map { $0 * 1000 })
        let counts = workload.steps.compactMap(\.snapshot).map { workload.text(of: $0).count }
        XCTAssertEqual(Array(counts.prefix(3)), [4, 8, 12])
        XCTAssertEqual(counts.last, F.mixedText.count)
    }

    func testTheFenceSends512CharactersEvery16MillisecondsThenEachBacktick() throws {
        let workload = try self.workload("fence-closed")
        let snapshots = workload.steps.compactMap(\.snapshot)
        let texts = snapshots.suffix(4).map(workload.text(of:))
        XCTAssertEqual(texts.map { String($0.suffix(4)) }, ["x  \n", "  \n`", " \n``", "\n```"])
        XCTAssertEqual(workload.text(of: snapshots[0]).count, 512)
        XCTAssertEqual(workload.steps[1].time - workload.steps[0].time, 16_000)
        let checkpoints = workload.steps.compactMap { step -> (Int, String)? in
            if case .checkpoint(let name) = step.event { return (step.time, name) }
            return nil
        }
        XCTAssertEqual(checkpoints.map(\.1), ["copy-open", "copy-closed"])
        // A one second pause separates the open fence from its first closing backtick.
        let firstBacktick = try XCTUnwrap(workload.steps.first { $0.snapshot?.utf8Count == F.fenceBody().utf8.count + 1 })
        XCTAssertEqual(firstBacktick.time - checkpoints[0].0, 1_000_000)
    }

    func testSplitCRLFSnapshotsEndBetweenCarriageReturnAndLineFeed() throws {
        let workload = try self.workload("fence-crlf-split")
        let split = workload.steps.compactMap(\.snapshot).map(workload.text(of:)).filter { $0.unicodeScalars.last == "\r" }
        XCTAssertFalse(split.isEmpty, "512-scalar chunks split some CRLF pairs")
        let whole = try self.workload("fence-crlf")
        XCTAssertTrue(whole.steps.compactMap(\.snapshot).allSatisfy { snapshot in
            whole.text(of: snapshot).unicodeScalars.last != "\r"
        }, "Character chunks never split CRLF, which is one Character")
    }

    func testTheCorrectionRepeatsRewritesAtEqualLengthTruncatesAndResumes() throws {
        let workload = try self.workload("mixed-correction")
        let snapshots = workload.steps.compactMap(\.snapshot)
        let repeatIndex = try XCTUnwrap(snapshots.indices.dropFirst().first { snapshots[$0].utf8Count == snapshots[$0 - 1].utf8Count })
        let original = snapshots[repeatIndex], rewrite = snapshots[repeatIndex + 1], truncation = snapshots[repeatIndex + 2]
        XCTAssertEqual(original.source, snapshots[repeatIndex - 1].source, "a repeat of the same text")
        XCTAssertGreaterThanOrEqual(original.utf8Count, F.mixedText.utf8.count / 2)
        XCTAssertEqual(rewrite.utf8Count, original.utf8Count, "the correction keeps the length")
        XCTAssertNotEqual(workload.text(of: rewrite), workload.text(of: original))
        XCTAssertTrue(workload.text(of: rewrite).contains("001 | VALUE"))
        XCTAssertEqual(workload.text(of: rewrite).count - workload.text(of: truncation).count, 37)
        XCTAssertGreaterThan(snapshots[repeatIndex + 3].utf8Count, truncation.utf8Count, "growth resumes")
        XCTAssertEqual(snapshots[repeatIndex + 3].source, rewrite.source, "from the corrected text")
    }

    func testStructureEditsInsertABlockBeforeTheTableAndDuplicateAParagraph() throws {
        let final = try XCTUnwrap(workload("structure-edits").finalText)
        let blocks = ChatMarkdown.blocks(from: final)
        XCTAssertEqual(blocks[3], .paragraph("Inserted before the table."))
        XCTAssertEqual(blocks[4], .table(header: ["A", "B"], rows: [["001", "value"]]))
        let read = ChatMarkdown.Block.paragraph("Read **this** and [help](https://example.org).")
        XCTAssertEqual(blocks[7], read)
        XCTAssertEqual(blocks[8], read, "the duplicate follows its original")
    }

    func testTheSwitchKeepsTheRowIDInAnotherConversation() throws {
        let snapshots = try workload("conversation-switch").steps.compactMap(\.snapshot)
        XCTAssertEqual(Set(snapshots.map(\.rowID)), [F.rowID])
        let conversations = snapshots.map(\.conversationID)
        XCTAssertEqual(conversations.first, F.conversationID)
        XCTAssertEqual(conversations.last, F.switchedConversationID)
        XCTAssertEqual(zip(conversations, conversations.dropFirst()).filter { $0 != $1 }.count, 1)
    }

    func testAccessIsLostMidStreamAndStaleResultsNameOlderGenerations() throws {
        let loss = try workload("access-loss")
        XCTAssertEqual(loss.steps.last?.event, .loseAccess)
        XCTAssertLessThan(loss.finalSnapshot!.utf8Count, F.fenceBody().utf8.count)

        let stale = try workload("stale-result")
        var latest = 0
        var staleCount = 0
        for step in stale.steps {
            switch step.event {
            case .snapshot(let snapshot): latest = snapshot.generation
            case .staleResult(let generation):
                XCTAssertLessThan(generation, latest)
                staleCount += 1
            default: break
            }
        }
        XCTAssertGreaterThan(staleCount, 0)
    }

    // MARK: Cursor

    func testTheCursorReturnsEveryStepOnceInOrderAndStopsAtCheckpoints() throws {
        let workload = try self.workload("fence-closed")
        var cursor = ChatReplayCursor(workload)
        var seen: [ChatReplayStep] = []
        var batches = 0
        // Waking late and irregularly still yields every step in order.
        var clock = 0
        while !cursor.isFinished {
            clock += [7_000, 33_000, 250_000][batches % 3]
            let batch = cursor.due(at: clock)
            if let checkpoint = batch.dropLast().first(where: { if case .checkpoint = $0.event { true } else { false } }) {
                XCTFail("a checkpoint ends its batch: \(checkpoint)")
            }
            seen += batch
            batches += 1
        }
        XCTAssertEqual(seen, workload.steps)
        XCTAssertNil(cursor.nextTime)
    }

    // MARK: Parser behaviour along the replay

    /// The code Copy takes at each instant is the parser's code for the
    /// snapshot on screen. While the fence is open the body keeps its last
    /// line feed, and a partial closer is code until it has three backticks.
    func testCopyDuringTheFenceIsTheParsersCodeForEachSnapshot() throws {
        let workload = try self.workload("fence-closed")
        let snapshots = workload.steps.compactMap(\.snapshot)
        let code = F.fenceCode()
        func codeBlock(_ text: String) -> String? {
            ChatMarkdown.blocks(from: text).compactMap { block -> String? in
                if case .code(_, let code) = block { return code }
                return nil
            }.first
        }
        let open = workload.text(of: snapshots[snapshots.count - 4])
        XCTAssertEqual(codeBlock(open), code + "\n", "an open fence keeps the trailing line break")
        XCTAssertEqual(codeBlock(workload.text(of: snapshots[snapshots.count - 3])), code + "\n`", "one backtick is code")
        XCTAssertEqual(codeBlock(workload.text(of: snapshots[snapshots.count - 2])), code + "\n``", "two backticks are code")
        XCTAssertEqual(codeBlock(workload.text(of: snapshots[snapshots.count - 1])), code, "three close the fence")
        XCTAssertEqual(codeBlock(try XCTUnwrap(self.workload("fence-crlf").finalText)), code, "CRLF copies as LF")
    }

    /// A snapshot cut between CR and LF leaves the CR on the last line,
    /// where the next snapshot's CRLF removes it.
    func testASplitCRLFLeavesACarriageReturnOnlyUntilTheLineFeedArrives() throws {
        let workload = try self.workload("fence-crlf-split")
        let snapshots = workload.steps.compactMap(\.snapshot)
        // Each split snapshot, the one after it, and the last.
        let split = snapshots.indices.filter { workload.sources[snapshots[$0].source].utf8.dropFirst(snapshots[$0].utf8Count - 1).first == UInt8(ascii: "\r") }
        XCTAssertFalse(split.isEmpty)
        let checked = Set(split + split.map { $0 + 1 } + [snapshots.count - 1]).filter(snapshots.indices.contains)
        for snapshot in checked.sorted().map({ snapshots[$0] }) {
            let text = workload.text(of: snapshot)
            let blocks = ChatMarkdown.blocks(from: text)
            guard case .code(_, let code)? = blocks.last else { continue }
            let carriageReturns = code.unicodeScalars.filter { $0 == "\r" }.count
            XCTAssertEqual(carriageReturns, text.unicodeScalars.last == "\r" ? 1 : 0, "g\(snapshot.generation)")
        }
    }

    /// Every boundary of every corpus case parses, keeps links to the allowed
    /// schemes, carries no image URL, and ends on the one-shot result.
    func testTheCorpusIsSafeAtEveryCharacterAndScalarBoundary() throws {
        for name in ["corpus-characters", "corpus-scalars"] {
            let workload = try self.workload(name)
            var finals: [String: String] = [:]
            for snapshot in workload.steps.compactMap(\.snapshot) {
                let text = workload.text(of: snapshot)
                finals[snapshot.rowID] = text
                for block in ChatMarkdown.blocks(from: text) {
                    for inline in Self.inlineTexts(block) {
                        let attributed = ChatMarkdown.inline(inline)
                        for run in attributed.runs {
                            XCTAssertNil(run.imageURL, "\(name) \(snapshot.rowID): image URL")
                            if let link = run.link {
                                XCTAssertTrue(
                                    ChatMarkdown.allowedLinkSchemes.contains(link.scheme?.lowercased() ?? ""),
                                    "\(name) \(snapshot.rowID): \(link)"
                                )
                            }
                        }
                    }
                }
            }
            for (index, item) in F.corpus.enumerated() {
                XCTAssertEqual(finals["corpus-\(index)-\(item.name)"], item.text, "\(name): ends on the exact text")
            }
        }
    }

    /// Promotion: a pipe line is prose until the first dash of its
    /// separator arrives, which already makes it a table.
    func testAPipeLineBecomesATableAtTheFirstDashOfItsSeparator() {
        let before = F.opening + "## Step 001\n\nRead **this** and [help](https://example.org).\n\nA | B\n"
        XCTAssertEqual(ChatMarkdown.blocks(from: before).last, .paragraph("A | B"))
        XCTAssertEqual(ChatMarkdown.blocks(from: before + "-").last, .table(header: ["A", "B"], rows: []))
        XCTAssertEqual(ChatMarkdown.blocks(from: before + "--- | ---\n").last, .table(header: ["A", "B"], rows: []))
    }

    // MARK: Statistics

    func testPercentilesUseNearestRank() {
        let values = (1...100).map(Double.init)
        XCTAssertEqual(ChatReplayStats.percentile(values, 0.5), 50)
        XCTAssertEqual(ChatReplayStats.percentile(values, 0.95), 95)
        XCTAssertEqual(ChatReplayStats.percentile(values, 0.99), 99)
        XCTAssertEqual(ChatReplayStats.percentile([3], 0.99), 3)
        XCTAssertEqual(ChatReplayStats.percentile([], 0.5), 0)
        let summary = ChatReplayStats.Summary([4, 1, 3, 2])
        XCTAssertEqual(summary.count, 4)
        XCTAssertEqual(summary.total, 10)
        XCTAssertEqual(summary.max, 4)
        XCTAssertEqual(summary.p50, 2)
    }

    private static func inlineTexts(_ block: ChatMarkdown.Block) -> [String] {
        switch block {
        case .paragraph(let text), .quote(let text), .heading(_, let text): [text]
        case .list(let items): items.map(\.text)
        case .table(let header, let rows): header + rows.flatMap { $0 }
        case .code, .rule: []
        }
    }
}
