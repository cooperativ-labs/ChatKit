import ChatCore
import SwiftUI

/// A rendered offset is meaningful only within a verified Markdown block.
enum ChatReadingText {
    struct Source: Equatable {
        let document: UUID
        let blockID: Int
        let startLine: Int
        let block: ChatMarkdown.Block

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.document == rhs.document && lhs.blockID == rhs.blockID && lhs.startLine == rhs.startLine
                && ChatMarkdownIdentity.identical(lhs.block, rhs.block)
        }

        func verifies(_ saved: Self, through offset: Int) -> Bool {
            if document == saved.document {
                guard blockID == saved.blockID else { return false }
            } else {
                // A lazy row can remount with fresh renderer identities.
                guard startLine == saved.startLine else { return false }
            }
            if ChatMarkdownIdentity.identical(block, saved.block) { return true }
            // Code uses the literal fence body. An append or shrink after the
            // complete logical line leaves the saved offset meaningful.
            guard case .code(let oldLanguage, let old) = saved.block,
                  case .code(let newLanguage, let new) = block, oldLanguage == newLanguage else { return false }
            let oldCode = old as NSString
            let newCode = new as NSString
            guard (0..<oldCode.length).contains(offset), offset < newCode.length else { return false }
            let oldLine = oldCode.lineRange(for: NSRange(location: offset, length: 0))
            let newLine = newCode.lineRange(for: NSRange(location: offset, length: 0))
            guard oldLine == newLine else { return false }
            let prefix = NSRange(location: 0, length: oldLine.upperBound)
            return oldCode.substring(with: prefix).utf8.elementsEqual(newCode.substring(with: prefix).utf8)
        }
    }

    struct Marker: Hashable {
        let rowID: String
        let document: UUID
        let blockID: Int
    }

    struct Position: Equatable {
        let marker: Marker
        let source: Source
        let offset: Int
        let relativeY: CGFloat
    }

    struct Frame: Equatable {
        let marker: Marker
        let source: Source
        let bounds: CGRect
        let fonts: ChatFonts
        let legibilityWeight: LegibilityWeight?
        let offsetAt: @MainActor (CGPoint) -> Int?
        let rectAt: @MainActor (Int) -> CGRect?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.marker == rhs.marker && lhs.bounds == rhs.bounds && lhs.fonts == rhs.fonts
                && lhs.legibilityWeight == rhs.legibilityWeight && lhs.source == rhs.source
        }

        @MainActor func sample(at guide: CGFloat, in viewport: CGRect) -> Position? {
            let point = CGPoint(x: viewport.minX + 1, y: guide)
            guard let offset = offsetAt(point), let rect = rectAt(offset) else { return nil }
            return Position(marker: marker, source: source, offset: offset,
                            relativeY: rect.minY - viewport.minY)
        }
    }

    @MainActor static func resolve(_ position: Position, in geometry: ChatReadingGeometry) -> Frame? {
        if let frame = geometry.textFrames[position.marker] {
            return frame.source.verifies(position.source, through: position.offset) ? frame : nil
        }
        let matches = geometry.textFrames.values.filter {
            $0.marker.rowID == position.marker.rowID && $0.source.document != position.source.document
                && $0.source.verifies(position.source, through: position.offset)
        }
        return matches.count == 1 ? matches.first : nil
    }
}
