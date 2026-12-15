import ChatCore
import Foundation

/// Geometry in the transcript's scroll coordinate space. A row is the proxy
/// target and may contain a separately measured header and logical members.
struct ChatReadingMarker: Hashable {
    let rowID: String
    let location: Location

    enum Location: Hashable {
        case row
        case header
        case member(String)
    }

    var itemID: String {
        if case .member(let id) = location { return id }
        return rowID
    }

    var isMember: Bool {
        if case .member = location { return true }
        return false
    }
}

struct ChatReadingGeometry: Equatable {
    var frames: [ChatReadingMarker: CGRect] = [:]
    var textFrames: [ChatReadingText.Marker: ChatReadingText.Frame] = [:]
    var viewport: CGRect = .zero
    var tailBottom: CGFloat?

    @MainActor
    func sample() -> ChatReadingSample? {
        guard !viewport.isEmpty else { return nil }
        let guide = min(viewport.minY + 32, viewport.maxY)
        let visible = frames.filter { marker, frame in
            guard !frame.isEmpty, frame.intersects(viewport) else { return false }
            if marker.location == .row {
                return frames[.init(rowID: marker.rowID, location: .header)] == nil
            }
            return true
        }.sorted { lhs, rhs in
            if lhs.value.minY != rhs.value.minY { return lhs.value.minY < rhs.value.minY }
            if lhs.key.rowID != rhs.key.rowID { return lhs.key.rowID < rhs.key.rowID }
            if lhs.key.itemID != rhs.key.itemID { return lhs.key.itemID < rhs.key.itemID }
            return lhs.key.location == .header && rhs.key.location != .header
        }
        let positions = visible.map { marker, frame in
            ChatReadingSample.Position(marker: marker, relativeY: frame.minY - viewport.minY)
        }
        // A nested marker at the guide is more specific than the enclosing
        // row. With no intersection, choose the closest visible content.
        let primary = visible.indices.min { lhs, rhs in
            let a = visible[lhs]
            let b = visible[rhs]
            let aDistance = max(a.value.minY - guide, guide - a.value.maxY, 0)
            let bDistance = max(b.value.minY - guide, guide - b.value.maxY, 0)
            if aDistance != bDistance { return aDistance < bDistance }
            if a.key.isMember != b.key.isMember { return a.key.isMember }
            return lhs < rhs
        }
        guard let primary else { return nil }
        let position = positions[primary]
        let text = textFrames.values.first {
            $0.marker.rowID == position.marker.itemID && $0.bounds.minY <= guide && guide < $0.bounds.maxY
        }?.sample(at: guide, in: viewport)
        return ChatReadingSample(
            primary: position,
            next: Array(positions[(primary + 1)...]),
            previous: Array(positions[..<primary].reversed()),
            text: text
        )
    }
}

struct ChatReadingSample: Equatable {
    struct Position: Equatable {
        let marker: ChatReadingMarker
        let relativeY: CGFloat
    }

    let primary: Position
    let next: [Position]
    let previous: [Position]
    var text: ChatReadingText.Position? = nil

    enum Resolution: Equatable {
        case position(Position)
        case materialize(rowID: String)
        case keepOffset
    }

    /// Resolve logical identity before looking for a frame. A surviving lazy
    /// row must be materialized before it can be distinguished from a
    /// collapsed or filtered member. A recycled row ID cannot replace a
    /// deleted logical item.
    func resolve(
        in snapshot: ChatSnapshot, geometry: ChatReadingGeometry, prependHint: String?
    ) -> Resolution {
        for saved in [primary] + next + previous {
            guard let rowID = snapshot.readingRowID(containing: saved.marker.itemID) else { continue }
            let marker = marker(for: saved.marker, in: rowID, geometry: geometry)
            guard geometry.frames[marker] != nil else { return .materialize(rowID: rowID) }
            return .position(.init(marker: marker, relativeY: saved.relativeY))
        }
        guard let prependHint, let rowID = snapshot.readingRowID(containing: prependHint) else {
            return .keepOffset
        }
        let marker = ChatReadingMarker(rowID: rowID, location: .row)
        guard geometry.frames[marker] != nil else { return .materialize(rowID: rowID) }
        return .position(.init(marker: marker, relativeY: 0))
    }

    private func marker(
        for saved: ChatReadingMarker, in rowID: String, geometry: ChatReadingGeometry
    ) -> ChatReadingMarker {
        let member = ChatReadingMarker(rowID: rowID, location: .member(saved.itemID))
        if (saved.isMember || saved.rowID != rowID), geometry.frames[member] != nil { return member }
        let header = ChatReadingMarker(rowID: rowID, location: .header)
        if (saved.location != .row || saved.rowID != rowID), geometry.frames[header] != nil {
            return header
        }
        return ChatReadingMarker(rowID: rowID, location: .row)
    }
}

/// A hint can be reused on successive pages. Compare the leading history
/// item as well, excluding opening context and the paging control.
struct ChatReadingHistoryHead: Equatable {
    let itemID: String?
    let prependHint: String?

    init(_ snapshot: ChatSnapshot) {
        itemID = snapshot.turns.lazy.compactMap { $0.prompt?.id ?? $0.entries.first?.id }.first
        prependHint = snapshot.paging.prependAnchorID
    }

    func prependHint(after previous: Self, in snapshot: ChatSnapshot) -> String? {
        guard let prependHint else { return nil }
        if prependHint != previous.prependHint { return prependHint }
        guard let oldFirst = previous.itemID, oldFirst != itemID,
              snapshot.readingRowID(containing: oldFirst) != nil else { return nil }
        return prependHint
    }
}

/// One transcript's paused position. Geometry during intentional movement
/// seeds the next position. Layout updates leave it frozen until the owner
/// supplies settled geometry. Tokens bind delayed work to this instance and
/// are replaced on a new restoration or an interruption.
final class ChatReadingAnchorState {
    private(set) var sample: ChatReadingSample?
    private(set) var prependHint: String?
    private var isFollowing = true
    private var isMoving = false
    private var token: UUID?
    private var latestGeometry = ChatReadingGeometry()

    @MainActor func followChanged(isFollowing: Bool) {
        guard self.isFollowing != isFollowing else { return }
        self.isFollowing = isFollowing
        if isFollowing { invalidate() }
        else { record(latestGeometry) }
    }

    func movementChanged(isMoving: Bool) {
        if isMoving && !self.isMoving { invalidate() }
        self.isMoving = isMoving
    }

    @MainActor func rebase(_ geometry: ChatReadingGeometry) {
        invalidate()
        record(geometry)
    }

    @MainActor func record(_ geometry: ChatReadingGeometry) {
        latestGeometry = geometry
        guard !isFollowing, isMoving || sample == nil else { return }
        if let position = geometry.sample() { sample = position }
    }

    func historyPrepended(hint: String) {
        guard !isFollowing, !isMoving else { return }
        prependHint = hint
    }

    func beginRestoration() -> UUID? {
        guard !isFollowing, !isMoving, sample != nil else { return nil }
        let request = UUID()
        token = request
        return request
    }

    func isCurrent(_ request: UUID) -> Bool { request == token }

    func finishWithoutSettlement(_ request: UUID) {
        guard isCurrent(request) else { return }
        token = nil
        prependHint = nil
    }

    @MainActor func settle(_ request: UUID, geometry: ChatReadingGeometry, preserving text: ChatReadingText.Position? = nil) {
        guard isCurrent(request) else { return }
        invalidate()
        record(geometry)
        if let text, sample?.primary.marker.itemID == text.marker.rowID { sample?.text = text }
    }

    func invalidate() {
        token = nil
        sample = nil
        prependHint = nil
        latestGeometry = ChatReadingGeometry()
    }
}

private extension ChatSnapshot {
    func readingRowID(containing itemID: String) -> String? {
        if openingContext?.id == itemID { return itemID }
        return rowID(containing: itemID)
    }
}
