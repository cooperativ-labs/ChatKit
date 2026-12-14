import SwiftUI

/// Lays a Markdown table out exactly as `Grid(alignment: .leading)` with
/// one `GridRow` per row and a `Divider` under the header would: columns as
/// wide as their widest cell, rows as tall as their tallest, cells leading
/// and centred vertically, the divider across the whole table.
///
/// `Grid` measures every cell again whenever any of them changes, so a table
/// still arriving costs more with each row: about 370 ms per update for 400
/// rows of six cells. This remembers each cell's size by its row, column and
/// text, and measures only cells it has not seen, so a growing table
/// measures its new row. Anything else a size depends on (type size, faces,
/// legibility, scale) is part of `Context`; when it changes every cell is
/// measured again.
///
/// Each cell is placed at its own ideal size, never squeezed: if a size were
/// ever stale, a cell would sit slightly out of line rather than be cut.
struct ChatTableLayout: Layout {
    /// Everything a cell's size depends on besides its text.
    struct Context: Equatable {
        var fonts: ChatFonts
        var legibilityWeight: LegibilityWeight?
        var displayScale: CGFloat
    }

    /// What a subview is: a cell, or the divider under the header.
    enum Role: Equatable {
        case cell(Cell)
        case divider
    }

    /// A cell, by where it is and what it says. The header is row 0.
    struct Cell: Hashable {
        var row: Int
        var column: Int
        var text: String
        var header: Bool
    }

    struct Key: LayoutValueKey {
        static let defaultValue: Role? = nil
    }

    var context: Context
    var horizontalSpacing: CGFloat = 14
    var verticalSpacing: CGFloat = 6

    struct Cache {
        var context: Context?
        var sizes: [Cell: CGSize] = [:]
        var arrangement: Arrangement?
    }

    /// Where everything goes, for the current subviews.
    struct Arrangement {
        var size: CGSize
        /// Per subview: its frame's origin and the proposal it is placed with.
        var origins: [CGPoint]
        var proposals: [ProposedViewSize]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.arrangement = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(subviews, &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let arrangement = arrange(subviews, &cache)
        for (index, subview) in subviews.enumerated() {
            let origin = arrangement.origins[index]
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                anchor: .topLeading,
                proposal: arrangement.proposals[index]
            )
        }
    }

    /// Cells measured since launch, for tests.
    static var measurements = 0

    private func arrange(_ subviews: Subviews, _ cache: inout Cache) -> Arrangement {
        if cache.context != context {
            cache.context = context
            cache.sizes = [:]
            cache.arrangement = nil
        }
        if let arrangement = cache.arrangement { return arrangement }

        // Sizes, from memory where the same cell was measured before. Cells
        // no longer shown are forgotten.
        var sizes: [Cell: CGSize] = [:]
        sizes.reserveCapacity(subviews.count)
        var subviewSizes = [CGSize](repeating: .zero, count: subviews.count)
        var columnWidths: [CGFloat] = []
        // Rows and the divider, top to bottom, as they first appear.
        enum Line { case row(Int), divider }
        var lines: [Line] = []
        var rowHeights: [Int: CGFloat] = [:]
        var lineOfSubview = [Int](repeating: 0, count: subviews.count)
        for (index, subview) in subviews.enumerated() {
            switch subview[Key.self] {
            case .cell(let cell)?:
                let size = sizes[cell] ?? cache.sizes[cell] ?? {
                    Self.measurements += 1
                    return subview.sizeThatFits(.unspecified)
                }()
                sizes[cell] = size
                subviewSizes[index] = size
                if cell.column >= columnWidths.count {
                    columnWidths += [CGFloat](repeating: 0, count: cell.column + 1 - columnWidths.count)
                }
                columnWidths[cell.column] = max(columnWidths[cell.column], size.width)
                if case .row(let row)? = lines.last, row == cell.row {
                } else {
                    lines.append(.row(cell.row))
                }
                rowHeights[cell.row] = max(rowHeights[cell.row] ?? 0, size.height)
            case .divider?, nil:
                lines.append(.divider)
            }
            lineOfSubview[index] = lines.count - 1
        }
        cache.sizes = sizes

        var columnX: [CGFloat] = []
        var x: CGFloat = 0
        for width in columnWidths {
            columnX.append(x)
            x += width + horizontalSpacing
        }
        let width = columnWidths.isEmpty ? 0 : x - horizontalSpacing

        // Divider heights depend on the table's width, so they come last.
        var lineHeights = [CGFloat](repeating: 0, count: lines.count)
        for (index, line) in lines.enumerated() {
            if case .row(let row) = line { lineHeights[index] = rowHeights[row] ?? 0 }
        }
        for (index, subview) in subviews.enumerated() where subview[Key.self].isDivider {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            subviewSizes[index] = CGSize(width: width, height: size.height)
            lineHeights[lineOfSubview[index]] = max(lineHeights[lineOfSubview[index]], size.height)
        }
        var lineY: [CGFloat] = []
        var y: CGFloat = 0
        for height in lineHeights {
            lineY.append(y)
            y += height + verticalSpacing
        }
        let height = lines.isEmpty ? 0 : y - verticalSpacing

        var origins = [CGPoint](repeating: .zero, count: subviews.count)
        var proposals = [ProposedViewSize](repeating: .unspecified, count: subviews.count)
        for (index, subview) in subviews.enumerated() {
            let line = lineOfSubview[index]
            let size = subviewSizes[index]
            switch subview[Key.self] {
            case .cell(let cell)?:
                origins[index] = CGPoint(x: columnX[cell.column], y: lineY[line] + (lineHeights[line] - size.height) / 2)
                // Its own ideal size: never squeezed.
                proposals[index] = .unspecified
            case .divider?, nil:
                origins[index] = CGPoint(x: 0, y: lineY[line] + (lineHeights[line] - size.height) / 2)
                proposals[index] = ProposedViewSize(width: width, height: size.height)
            }
        }
        let arrangement = Arrangement(size: CGSize(width: width, height: height), origins: origins, proposals: proposals)
        cache.arrangement = arrangement
        return arrangement
    }
}

private extension Optional where Wrapped == ChatTableLayout.Role {
    var isDivider: Bool {
        switch self {
        case .divider?, nil: true
        case .cell?: false
        }
    }
}
