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
struct ChatMarkdownView: View, Equatable {
    let text: String
    var style: ChatTextStyle = .body

    var body: some View {
        let blocks = ChatMarkdown.blocks(from: text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                ChatMarkdownBlock(block: block, style: style)
            }
        }
        .textSelection(.enabled)
    }
}

private struct ChatMarkdownBlock: View {
    let block: ChatMarkdown.Block
    let style: ChatTextStyle

    @Environment(\.chatTypography) private var typography
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch block {
        case .paragraph(let text):
            ChatSelectableText(ChatMarkdown.inline(text), style: .init(font: .init(style: style)), quotable: true)
        case .heading(let level, let text):
            ChatSelectableText(
                ChatMarkdown.inline(text),
                style: .init(font: level <= 2
                    ? .init(style: .title3, weight: .semibold, role: .heading)
                    : .init(style: .headline, role: .heading)),
                quotable: true
            )
            .accessibilityAddTraits(.isHeader)
        case .code(let language, let code):
            ChatCodeBlock(language: language, code: code)
        case .list(let items):
            // One text view for the whole list, so a selection can run
            // across items.
            ChatSelectableText(
                lines: items.map {
                    ChatSelectableText.Line(marker: $0.marker, depth: $0.depth, text: ChatMarkdown.inline($0.text))
                },
                style: .init(font: .init(style: style)),
                quotable: true
            )
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, text in
                            cell(text, .semibold)
                        }
                    }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, text in
                                cell(text)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        case .quote(let text):
            ChatSelectableText(ChatMarkdown.inline(text), style: .init(font: .init(style: style), tone: .secondary), quotable: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
        case .rule:
            Divider()
        }
    }

    private func cell(_ text: String, _ weight: ChatTypography.Weight? = nil) -> some View {
        let fonts = ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize)
        return Text(fonts.inline(ChatMarkdown.inline(text), ChatFontSpec(style: .callout, weight: weight)))
            .chatFont(.callout, weight)
    }
}

/// Whitespace-exact code that scrolls sideways instead of wrapping, with a
/// copy action for the whole block.
struct ChatCodeBlock: View {
    let language: String?
    let code: String

    @State private var copied = false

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
                    ChatPasteboard.copy(code)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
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
