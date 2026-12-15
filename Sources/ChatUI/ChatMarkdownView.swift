import ChatCore
import SwiftUI

/// Renders agent prose through `ChatMarkdown`: blocks natively, inline
/// constructs through Foundation's attributed Markdown. Prose, lists and code
/// are `ChatSelectableText`, so a reader can select a phrase instead of
/// copying a whole block.
///
/// Prose, headings, lists, Markdown quotes and the body of a code block can
/// be quoted when the reply around them allows it (`chatQuoteSourceID`).
/// Tables, the code block's label and its Copy button cannot.
///
/// Nothing here loads a resource: image references are dropped, raw HTML is
/// already literal text, and links open only when tapped.
///
/// Each block keeps its view across snapshots of a growing or corrected
/// message (`ChatMarkdownIdentity`), so a block whose content did not change
/// is not redrawn, and a reader's selection in it stays where it is.
///
/// A message's first content is drawn in the update that brings it. Later
/// snapshots are parsed off the main actor and drawn at most every 33 ms,
/// always ending on the newest (`ChatMarkdownFeed`), so a burst of
/// snapshots costs a few layout passes instead of one each.
struct ChatMarkdownView: View, Equatable {
    let text: String
    var style: ChatTextStyle = .body

    @State private var feed = ChatMarkdownFeed()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.style == rhs.style && lhs.text.utf8.count == rhs.text.utf8.count && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    var body: some View {
        let feed = feed
        ChatMarkdownBlocks(
            entries: feed.entries(for: text),
            version: feed.version,
            document: feed.identity.readingDocumentID,
            style: style,
            inline: feed.identity.inline
        )
        .equatable()
        // No cancelling on disappear: a lazy row scrolled away keeps its
        // state and must still end on its newest snapshot. When the row or
        // its conversation goes, the feed goes with it, and work still in
        // flight finds nothing to update.
    }
}

/// The blocks a message shows. Drawn again only when the feed commits.
private struct ChatMarkdownBlocks: View, Equatable {
    let entries: [ChatMarkdownIdentity.Entry]
    let version: Int
    let document: UUID
    let style: ChatTextStyle
    let inline: (String) -> AttributedString

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.version == rhs.version && lhs.document == rhs.document && lhs.style == rhs.style && lhs.entries.count == rhs.entries.count
            && zip(lhs.entries, rhs.entries).allSatisfy { $0.id == $1.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(entries) { entry in
                ChatMarkdownBlock(block: entry.block, startLine: entry.startLine, style: style, inline: inline)
                    .equatable()
                    .environment(\.chatReadingTextSource, .init(
                        document: document, blockID: entry.id, startLine: entry.startLine, block: entry.block
                    ))
            }
        }
        .textSelection(.enabled)
    }
}

private struct ChatMarkdownBlock: View, Equatable {
    let block: ChatMarkdown.Block
    let startLine: Int
    let style: ChatTextStyle
    /// The row's inline cache. Results depend on the text alone, never on
    /// fonts or colors, which are applied below and follow the environment.
    let inline: (String) -> AttributedString

    @Environment(\.chatActionTarget) private var actionTarget

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.style == rhs.style && lhs.startLine == rhs.startLine && ChatMarkdownIdentity.identical(lhs.block, rhs.block)
    }

    var body: some View {
        switch block {
        case .paragraph(let text):
            ChatSelectableText(inline(text), style: .init(font: .init(style: style)), quotable: true)
        case .heading(let level, let text):
            ChatSelectableText(
                inline(text),
                style: .init(font: level <= 2
                    ? .init(style: .title3, weight: .semibold, role: .heading)
                    : .init(style: .headline, role: .heading)),
                quotable: true
            )
            .accessibilityAddTraits(.isHeader)
        case .code(let language, let code):
            ChatCodeBlock(language: language, code: code)
                .environment(\.chatActionTarget, codeTarget)
        case .list(let items):
            // One text view for the whole list, so a selection can run
            // across items.
            ChatSelectableText(
                lines: items.map {
                    ChatSelectableText.Line(marker: $0.marker, depth: $0.depth, text: inline($0.text))
                },
                style: .init(font: .init(style: style)),
                quotable: true
            )
        case .table(let header, let rows):
            ChatMarkdownTable(header: header, rows: rows, inline: inline)
        case .quote(let text):
            ChatSelectableText(inline(text), style: .init(font: .init(style: style), tone: .secondary), quotable: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
        case .rule:
            Divider()
        }
    }

    private var codeTarget: ChatActionTarget? {
        guard case .message(let id) = actionTarget else { return nil }
        return .code(messageID: id, blockStartLine: startLine)
    }
}

/// A table that scrolls sideways.
private struct ChatMarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let inline: (String) -> AttributedString

    var body: some View {
        ScrollView(.horizontal) {
            ChatTableContent(header: header, rows: rows, inline: inline)
                .padding(.vertical, 2)
        }
    }
}

/// A table's cells, its header set apart by a divider. Laid out by
/// `ChatTableLayout`, so a table still arriving measures only its new cells,
/// and each cell is an equatable view, so a cell that did not change is not
/// built again.
struct ChatTableContent: View {
    let header: [String]
    let rows: [[String]]
    let inline: (String) -> AttributedString

    @Environment(\.chatTypography) private var typography
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let fonts = ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize)
        ChatTableLayout(context: .init(fonts: fonts, legibilityWeight: legibilityWeight, displayScale: displayScale)) {
            ForEach(Array(header.enumerated()), id: \.offset) { column, text in
                ChatTableCell(text: text, weight: .semibold, fonts: fonts, inline: inline)
                    .equatable()
                    .layoutValue(key: ChatTableLayout.Key.self, value: .cell(.init(row: 0, column: column, text: text, header: true)))
            }
            Divider()
                .layoutValue(key: ChatTableLayout.Key.self, value: .divider)
            ForEach(Array(rows.enumerated()), id: \.offset) { row, cells in
                ForEach(Array(cells.enumerated()), id: \.offset) { column, text in
                    ChatTableCell(text: text, weight: nil, fonts: fonts, inline: inline)
                        .equatable()
                        .layoutValue(key: ChatTableLayout.Key.self, value: .cell(.init(row: row + 1, column: column, text: text, header: false)))
                }
            }
        }
    }
}

/// One table cell. Equal when its text, weight and fonts are.
struct ChatTableCell: View, Equatable {
    let text: String
    let weight: ChatTypography.Weight?
    let fonts: ChatFonts
    let inline: (String) -> AttributedString

    /// Cells built since launch, for tests.
    static var bodies = 0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.weight == rhs.weight && lhs.fonts == rhs.fonts && lhs.text == rhs.text
    }

    var body: some View {
        let _ = Self.bodies += 1
        Text(fonts.inline(inline(text), ChatFontSpec(style: .callout, weight: weight)))
            .chatFont(.callout, weight)
    }
}

/// Whitespace-exact code that scrolls sideways instead of wrapping, with a
/// copy action for the whole block.
struct ChatCodeBlock: View {
    let language: String?
    let code: String

    /// Exactly what Copy put on the pasteboard, for a moment. The block says
    /// "Copied" only while it still shows that code: once a growing or
    /// corrected fence changes, the feedback would describe other code.
    @State private var copiedCode: String?

    private var copied: Bool {
        guard let copiedCode else { return false }
        return copiedCode.utf8.count == code.utf8.count && copiedCode.utf8.elementsEqual(code.utf8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if let language {
                    Text(language)
                        .chatFont(.caption2, role: .monospace)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    let copying = code
                    ChatPasteboard.copy(copying)
                    ChatRenderProbe.copied?(copying)
                    copiedCode = copying
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        if copiedCode.map({ $0.utf8.elementsEqual(copying.utf8) }) == true { copiedCode = nil }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "Copied" : "Copy code")
                .accessibilityIdentifier("conversation.code.copy")
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)

            ScrollView(.horizontal) {
                ChatSelectableText(
                    AttributedString(code),
                    style: .init(font: .init(style: .footnote, role: .monospace), wraps: false),
                    quotable: true
                )
                .padding(10)
            }
        }
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ChatDiffDisclosure: View {
    let diff: String

    @Environment(\.chatColors) private var colors

    var body: some View {
        DisclosureGroup("Diff") {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                        Text(String(line))
                            .foregroundStyle(
                                line.hasPrefix("+") ? colors.success
                                    : line.hasPrefix("-") ? colors.failure : colors.text ?? .primary
                            )
                    }
                }
                .chatFont(.caption, role: .monospace)
                .textSelection(.enabled)
            }
            .frame(maxHeight: 200)
        }
        .chatFont(.caption)
    }
}

enum ChatPasteboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
