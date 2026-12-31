import ChatCore
import Foundation

/// Gives each block of one rendered message an identifier that survives the
/// message's next snapshot, so a block the reader is looking at keeps its
/// view, and with it their selection and focus, while the rest changes.
///
/// It lives in one `ChatMarkdownView`'s state. That view sits at one content
/// slot of one row, and the transcript starts over for another conversation,
/// so identifiers are scoped by conversation, row and slot without naming
/// any of them. Identifiers are never derived from the text: they are
/// counters, handed out once and never reused.
///
/// Each new snapshot is matched against the previous one:
///
/// 1. Blocks with byte-identical content keep their identifier, first the
///    unchanged prefix, then the unchanged suffix (a correction or a
///    truncation that leaves later blocks alone).
/// 2. In what remains, a block whose content occurs exactly once on each
///    side keeps its identifier, in order. A block inserted before the one
///    being read therefore does not take its place. Repeated content is
///    ambiguous: it is matched only by position against an identical
///    neighbour, and otherwise gets a new identifier.
/// 3. Between those, a block of the same kind that starts the same number of
///    lines after the last matched block is the same block, grown or edited:
///    a paragraph, list, table or fence still arriving, or a corrected
///    value. A change of kind, such as a pipe line becoming a table, starts
///    a new block.
///
/// Comparisons are on UTF-8 bytes, so a rewrite between composed and
/// decomposed forms of the same characters is a change.
final class ChatMarkdownIdentity {
    let readingDocumentID = UUID()

    struct Entry: Identifiable {
        let id: Int
        let block: ChatMarkdown.Block
        let startLine: Int
    }

    private struct Placed {
        let id: Int
        let block: ChatMarkdown.Block
        let lines: Range<Int>
    }

    private var text: String?
    private var placed: [Placed] = []
    private var nextID = 0
    private(set) var entries: [Entry] = []

    /// Inline results by exact text, kept for one update after their last use.
    private var inlineCurrent: [ByteKey: AttributedString] = [:]
    private var inlinePrevious: [ByteKey: AttributedString] = [:]

    /// The blocks of `text`, each with its identifier. Asking again for the
    /// same bytes parses nothing.
    func update(_ text: String) -> [Entry] {
        if let current = self.text, current.utf8.elementsEqual(text.utf8) { return entries }
        let parsed = ChatRenderProbe.measure(.parse, size: text.utf8.count) {
            ChatMarkdown.sourcedBlocks(from: text)
        }
        return apply(parsed, of: text)
    }

    /// The text this identity last matched, if any.
    var current: String? { text }

    /// Matches blocks parsed elsewhere, from exactly `text`, against the
    /// last update. The parse is pure, so it may run off the main actor; the
    /// matching and everything after it stay on the caller's.
    @discardableResult
    func apply(_ parsed: [ChatMarkdown.SourcedBlock], of text: String) -> [Entry] {
        let ids = match(parsed)
        placed = zip(parsed, ids).map { Placed(id: $1, block: $0.block, lines: $0.lines) }
        entries = placed.map { Entry(id: $0.id, block: $0.block, startLine: $0.lines.lowerBound) }
        self.text = text
        inlinePrevious = inlineCurrent
        inlineCurrent = [:]
        return entries
    }

    /// `ChatMarkdown.inline(_:)`, reused while a block's text is unchanged.
    func inline(_ text: String) -> AttributedString {
        let key = ByteKey(text)
        if let hit = inlineCurrent[key] { return hit }
        let result = inlinePrevious[key] ?? ChatRenderProbe.measure(.inline, size: text.utf8.count) {
            ChatMarkdown.inline(text)
        }
        inlineCurrent[key] = result
        return result
    }

    // MARK: Matching

    private func match(_ new: [ChatMarkdown.SourcedBlock]) -> [Int] {
        var ids = [Int?](repeating: nil, count: new.count)
        pair(old: 0..<placed.count, new: 0..<new.count, oldAfter: 0, newAfter: 0, new, &ids)
        return ids.map { id in
            if let id { return id }
            defer { nextID += 1 }
            return nextID
        }
    }

    /// Pairs blocks of `old` and `new` ranges. `oldAfter` and `newAfter` are
    /// the lines just past the last block matched before each range.
    private func pair(
        old: Range<Int>, new: Range<Int>, oldAfter: Int, newAfter: Int,
        _ blocks: [ChatMarkdown.SourcedBlock], _ ids: inout [Int?]
    ) {
        var old = old, new = new, oldAfter = oldAfter, newAfter = newAfter

        // Unchanged prefix.
        while let o = old.first, let n = new.first, Self.identical(placed[o].block, blocks[n].block) {
            ids[n] = placed[o].id
            oldAfter = placed[o].lines.upperBound
            newAfter = blocks[n].lines.upperBound
            old = old.dropFirst()
            new = new.dropFirst()
        }
        // Unchanged suffix.
        while let o = old.last, let n = new.last, Self.identical(placed[o].block, blocks[n].block) {
            ids[n] = placed[o].id
            old = old.dropLast()
            new = new.dropLast()
        }
        guard !old.isEmpty, !new.isEmpty else { return }

        // Content that occurs once on each side, kept in order.
        let anchors = uniqueAnchors(old: old, new: new, blocks)
        if !anchors.isEmpty {
            var o = old.lowerBound, n = new.lowerBound
            var oAfter = oldAfter, nAfter = newAfter
            for (oa, na) in anchors {
                pair(old: o..<oa, new: n..<na, oldAfter: oAfter, newAfter: nAfter, blocks, &ids)
                ids[na] = placed[oa].id
                oAfter = placed[oa].lines.upperBound
                nAfter = blocks[na].lines.upperBound
                o = oa + 1
                n = na + 1
            }
            pair(old: o..<old.upperBound, new: n..<new.upperBound, oldAfter: oAfter, newAfter: nAfter, blocks, &ids)
            return
        }

        // The same block grown or edited in place: same kind, same distance
        // from what precedes it.
        let o = old.lowerBound, n = new.lowerBound
        guard Self.sameKind(placed[o].block, blocks[n].block),
              placed[o].lines.lowerBound - oldAfter == blocks[n].lines.lowerBound - newAfter
        else { return }
        ids[n] = placed[o].id
        pair(
            old: (o + 1)..<old.upperBound, new: (n + 1)..<new.upperBound,
            oldAfter: placed[o].lines.upperBound, newAfter: blocks[n].lines.upperBound, blocks, &ids
        )
    }

    /// Index pairs of blocks whose content is unique within both ranges,
    /// keeping the longest run that is in order on both sides.
    private func uniqueAnchors(
        old: Range<Int>, new: Range<Int>, _ blocks: [ChatMarkdown.SourcedBlock]
    ) -> [(Int, Int)] {
        var oldCounts: [BlockKey: (count: Int, index: Int)] = [:]
        for o in old {
            let key = BlockKey(placed[o].block)
            oldCounts[key, default: (0, o)].count += 1
        }
        var newCounts: [BlockKey: (count: Int, index: Int)] = [:]
        for n in new {
            let key = BlockKey(blocks[n].block)
            guard oldCounts[key] != nil else { continue }
            newCounts[key, default: (0, n)].count += 1
        }
        let candidates = newCounts
            .compactMap { key, value -> (Int, Int)? in
                guard value.count == 1, let old = oldCounts[key], old.count == 1 else { return nil }
                return (old.index, value.index)
            }
            .sorted { $0.1 < $1.1 }
        return Self.longestIncreasing(candidates)
    }

    /// The longest subsequence of `pairs` (sorted by the second index) whose
    /// first indices also increase.
    private static func longestIncreasing(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        guard pairs.count > 1 else { return pairs }
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[tails[middle]].0 < pair.0 { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var result: [(Int, Int)] = []
        var index = tails.last ?? -1
        while index >= 0 {
            result.append(pairs[index])
            index = previous[index]
        }
        return result.reversed()
    }

    // MARK: Comparing blocks

    /// Byte equality, the comparison every renderer decision uses.
    static func bytesEqual(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return same(a, b)
    }

    static func identical(_ a: ChatMarkdown.Block, _ b: ChatMarkdown.Block) -> Bool {
        switch (a, b) {
        case (.paragraph(let x), .paragraph(let y)), (.quote(let x), .quote(let y)):
            return same(x, y)
        case (.heading(let l1, let x), .heading(let l2, let y)):
            return l1 == l2 && same(x, y)
        case (.code(let l1, let x), .code(let l2, let y)):
            return same(l1 ?? "", l2 ?? "") && (l1 == nil) == (l2 == nil) && same(x, y)
        case (.list(let x), .list(let y)):
            return x.count == y.count && zip(x, y).allSatisfy {
                $0.depth == $1.depth && same($0.marker, $1.marker) && same($0.text, $1.text)
            }
        case (.table(let h1, let r1), .table(let h2, let r2)):
            return same(h1, h2) && r1.count == r2.count && zip(r1, r2).allSatisfy { same($0, $1) }
        case (.rule, .rule):
            return true
        default:
            return false
        }
    }

    static func sameKind(_ a: ChatMarkdown.Block, _ b: ChatMarkdown.Block) -> Bool {
        switch (a, b) {
        case (.paragraph, .paragraph), (.heading, .heading), (.code, .code), (.list, .list),
             (.table, .table), (.quote, .quote), (.rule, .rule):
            true
        default:
            false
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.utf8Equal(b)
    }

    private static func same(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { same($0, $1) }
    }
}

extension String {
    /// Whether both strings have the same UTF-8 bytes. Unlike `==`, composed
    /// and decomposed forms of the same characters differ.
    func utf8Equal(_ other: String) -> Bool {
        utf8.count == other.utf8.count && utf8.elementsEqual(other.utf8)
    }
}

/// A block compared and hashed by its bytes.
private struct BlockKey: Hashable {
    let block: ChatMarkdown.Block

    init(_ block: ChatMarkdown.Block) { self.block = block }

    static func == (lhs: Self, rhs: Self) -> Bool { ChatMarkdownIdentity.identical(lhs.block, rhs.block) }

    func hash(into hasher: inout Hasher) {
        func add(_ text: String) {
            hasher.combine(text.utf8.count)
            for byte in text.utf8 { hasher.combine(byte) }
        }
        switch block {
        case .paragraph(let text): hasher.combine(0); add(text)
        case .heading(let level, let text): hasher.combine(1); hasher.combine(level); add(text)
        case .code(let language, let code):
            hasher.combine(2)
            hasher.combine(language != nil)
            add(language ?? "")
            // Long fences hash by length and ends; equality still compares every byte.
            hasher.combine(code.utf8.count)
            for byte in code.utf8.prefix(256) { hasher.combine(byte) }
            for byte in code.utf8.suffix(256) { hasher.combine(byte) }
        case .list(let items):
            hasher.combine(3)
            for item in items { hasher.combine(item.depth); add(item.marker); add(item.text) }
        case .table(let header, let rows):
            hasher.combine(4)
            header.forEach(add)
            for row in rows { hasher.combine(row.count); row.forEach(add) }
        case .quote(let text): hasher.combine(5); add(text)
        case .rule: hasher.combine(6)
        }
    }
}

/// A string compared and hashed by its bytes, not by canonical equivalence.
private struct ByteKey: Hashable {
    let text: String

    init(_ text: String) { self.text = text }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text.utf8Equal(rhs.text)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(text.utf8.count)
        for byte in text.utf8 { hasher.combine(byte) }
    }
}
