#if canImport(UIKit)
import ChatCore
import ChatReplay
import SwiftUI
import UIKit
import XCTest
@testable import ChatUI

/// Tables drawn by `ChatTableLayout` are the tables `Grid` drew, pixel for
/// pixel, and a growing table measures only its new cells.
@MainActor
final class ChatTableLayoutTests: XCTestCase {
    /// The table as ChatKit drew it before: one `GridRow` per row and a
    /// divider under the header.
    private struct GridTable: View {
        let header: [String]
        let rows: [[String]]

        @Environment(\.chatTypography) private var typography
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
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
        }

        private func cell(_ text: String, _ weight: ChatTypography.Weight? = nil) -> some View {
            let fonts = ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize)
            return Text(fonts.inline(ChatMarkdown.inline(text), ChatFontSpec(style: .callout, weight: weight)))
                .chatFont(.callout, weight)
        }
    }

    private func pixels<V: View>(_ view: V, size: DynamicTypeSize, bold: Bool, rtl: Bool = false) throws -> (CGSize, Data) {
        let controller = UIHostingController(rootView: view
            .environment(\.dynamicTypeSize, size)
            .environment(\.legibilityWeight, bold ? .bold : .regular)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .fixedSize()
            .background(Color.white))
        controller.sizingOptions = .intrinsicContentSize
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 3000, height: 3000))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let fitting = controller.sizeThatFits(in: CGSize(width: 3000, height: 3000))
        controller.view.frame = CGRect(origin: .zero, size: fitting)
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: fitting, format: format).image { _ in
            controller.view.drawHierarchy(in: CGRect(origin: .zero, size: fitting), afterScreenUpdates: true)
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: cgImage.width, height: cgImage.height, bitsPerComponent: 8, bytesPerRow: cgImage.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        // Something was drawn: not a blank page.
        XCTAssertTrue(bytes.contains { $0 < 128 }, "drawn")
        return (fitting, Data(bytes))
    }

    private static let tables: [(name: String, header: [String], rows: [[String]])] = [
        ("small", ["A", "B"], [["001", "value"]]),
        ("header only", ["Name", "Value"], []),
        ("inline", ["Name", "**Bold** head", "`code`"], [
            ["`a|b`", "1", "[link](https://example.org)"],
            ["*it*", "~~gone~~", "**strong** and `mono`"],
        ]),
        ("ragged", ["One", "Two", "Three"], [["only"], ["a", "b", "c"], ["x", "y"], ["", "empty first", ""]]),
        ("unicode", ["Emoji", "Script"], [["🚀👩‍👩‍👧‍👦 🇨🇦", "日本語"], ["Cafe\u{301}", "مرحبا بالعالم"], ["Z\u{335}\u{30d}a\u{336}", "𝔘𝔫𝔦"]]),
        ("wide", ["Path", "Note"], [[String(repeating: "long ", count: 40), "end"], ["short", "x"]]),
        ("large", ["#", "File", "Result", "Time", "Log", "Note"],
         ChatTableLayoutTests.parsedRows(40)),
    ]

    /// The large replay table's first rows, as the parser splits them.
    private static func parsedRows(_ count: Int) -> [[String]] {
        let text = "| # | File | Result | Time | Log | Note |\n|---|---|---|---:|---|---|\n"
            + (1...count).map(ChatReplayFixtures.largeTableRow).joined()
        guard case .table(_, let rows)? = ChatMarkdown.blocks(from: text).first else { return [] }
        return rows
    }

    func testTablesDrawExactlyAsGridDrewThem() throws {
        for table in Self.tables {
            for size in [DynamicTypeSize.large, .xSmall, .accessibility2] {
                for bold in [false, true] {
                    let grid = try pixels(GridTable(header: table.header, rows: table.rows), size: size, bold: bold)
                    let layout = try pixels(
                        ChatTableContent(header: table.header, rows: table.rows, inline: ChatMarkdown.inline),
                        size: size, bold: bold
                    )
                    XCTAssertEqual(layout.0, grid.0, "\(table.name) \(size) bold \(bold): size")
                    XCTAssertTrue(layout.1 == grid.1, "\(table.name) \(size) bold \(bold): pixels")
                }
            }
            let grid = try pixels(GridTable(header: table.header, rows: table.rows), size: .large, bold: false, rtl: true)
            let layout = try pixels(
                ChatTableContent(header: table.header, rows: table.rows, inline: ChatMarkdown.inline),
                size: .large, bold: false, rtl: true
            )
            XCTAssertEqual(layout.0, grid.0, "\(table.name) right to left: size")
            XCTAssertTrue(layout.1 == grid.1, "\(table.name) right to left: pixels")
        }
    }

    /// Counts how often SwiftUI asks a cell for its size.
    private final class Counter {
        var count = 0
    }

    private struct CountedCell: Layout {
        let counter: Counter
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            counter.count += 1
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: proposal)
        }
    }

    @Observable
    final class Rows {
        var count = 1
        var size = DynamicTypeSize.large
    }

    private struct Growing: View {
        let rows: Rows
        let counter: Counter
        var body: some View {
            ChatTableLayout(context: .init(
                fonts: ChatFonts(typography: .system, dynamicTypeSize: rows.size), legibilityWeight: nil, displayScale: 3
            )) {
                ForEach(0..<rows.count, id: \.self) { row in
                    ForEach(0..<6, id: \.self) { column in
                        CountedCell(counter: counter) { Text("r\(row) c\(column)") }
                            .layoutValue(key: ChatTableLayout.Key.self, value: .cell(.init(
                                row: row, column: column, text: "r\(row) c\(column)", header: row == 0
                            )))
                    }
                }
            }
            .fixedSize()
        }
    }

    @Observable
    final class Table {
        var rows: [[String]] = []
    }

    private struct GrowingTable: View {
        let table: Table
        var body: some View {
            ChatTableContent(header: ["#", "File", "Result", "Time", "Log", "Note"], rows: table.rows, inline: ChatMarkdown.inline)
                .fixedSize()
        }
    }

    /// The real table: each new row builds and measures only its own cells.
    func testAGrowingMarkdownTableBuildsOnlyItsNewCells() {
        let table = Table()
        let controller = UIHostingController(rootView: GrowingTable(table: table))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
        let all = Self.parsedRows(120)
        table.rows = Array(all.prefix(100))
        settle()
        // The first update after the window settles may rebuild everything.
        table.rows = Array(all.prefix(101))
        settle()
        for count in 102...120 {
            let bodies = ChatTableCell.bodies, measured = ChatTableLayout.measurements
            table.rows = Array(all.prefix(count))
            settle()
            XCTAssertEqual(ChatTableCell.bodies - bodies, 6, "only the new cells are built")
            XCTAssertEqual(ChatTableLayout.measurements - measured, 6, "one new row of six cells")
        }
    }

    func testAGrowingTableMeasuresOnlyItsNewCells() {
        let rows = Rows(), counter = Counter()
        let controller = UIHostingController(rootView: Growing(rows: rows, counter: counter))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
        rows.count = 100
        settle()
        for _ in 0..<20 {
            let before = ChatTableLayout.measurements
            rows.count += 1
            settle()
            XCTAssertEqual(ChatTableLayout.measurements - before, 6, "one new row of six cells")
        }
        // Another type size measures everything again.
        let before = ChatTableLayout.measurements
        rows.size = .xxLarge
        settle()
        XCTAssertEqual(ChatTableLayout.measurements - before, rows.count * 6)
    }
}
#endif
