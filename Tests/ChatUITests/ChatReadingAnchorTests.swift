import ChatCore
import XCTest
@testable import ChatUI

final class ChatReadingAnchorTests: XCTestCase {
    func testCodeContinuityRequiresTheCompleteOriginalLine() {
        let document = UUID()
        func source(_ code: String, id: Int = 0, start: Int = 2) -> ChatReadingText.Source {
            .init(document: document, blockID: id, startLine: start, block: .code(language: "swift", code: code))
        }
        let original = source("first\n🙂 reading\nthird")
        XCTAssertTrue(source("first\n🙂 reading\nmore\ntext", start: 17).verifies(original, through: 6))
        XCTAssertFalse(source("first\n🙂 rewrote\nthird").verifies(original, through: 6))
        XCTAssertFalse(source("earlier\nfirst\n🙂 reading\nthird").verifies(original, through: 6))
        XCTAssertFalse(source("first\n🙂 reading\nthird", id: 1).verifies(original, through: 6))
    }

    @MainActor func testProseRestoresSavedCharacterAcrossReflowAndRejectsAnEdit() async throws {
        let document = UUID()
        let marker = ChatReadingText.Marker(rowID: "prose", document: document, blockID: 0)
        func frame(_ markdown: String, lineTop: CGFloat) -> ChatReadingText.Frame {
            .init(marker: marker, source: .init(document: document, blockID: 0,
                                               startLine: 0, block: .paragraph(markdown)),
                  bounds: CGRect(x: 0, y: 0, width: 100, height: 100),
                  fonts: .init(typography: .init(), dynamicTypeSize: .large), legibilityWeight: nil,
                  offsetAt: { _ in 5 },
                  rectAt: { $0 == 5 ? CGRect(x: 0, y: lineTop, width: 8, height: 10) : nil })
        }
        var geometry = geometry([row("prose"): (0, 100)])
        geometry.textFrames[marker] = frame("Same *rendered* paragraph", lineTop: 31)
        let saved = try XCTUnwrap(geometry.sample()?.text)
        XCTAssertEqual(saved.offset, 5)
        XCTAssertEqual(saved.relativeY, 31)
        geometry.textFrames[marker] = frame("Same *rendered* paragraph", lineTop: 63)
        XCTAssertEqual(ChatReadingText.resolve(saved, in: geometry)?.rectAt(saved.offset)?.minY, 63)
        geometry.textFrames[marker] = frame("Edit *rendered* paragraph", lineTop: 63)
        XCTAssertNil(ChatReadingText.resolve(saved, in: geometry))
    }

    @MainActor func testReadingGuideRetainsSignedOffsetsAndOrdersVisibleNeighbors() async throws {
        let above = row("above")
        let primary = row("long")
        let below = row("below")
        let geometry = geometry([
            above: (90, 25), primary: (115, 55), below: (175, 30),
            row("outside"): (260, 20),
        ], top: 100)

        let sample = try XCTUnwrap(geometry.sample())
        XCTAssertEqual(sample.primary, .init(marker: primary, relativeY: 15))
        XCTAssertEqual(sample.next, [.init(marker: below, relativeY: 75)])
        XCTAssertEqual(sample.previous, [.init(marker: above, relativeY: -10)])

        let long = try XCTUnwrap(self.geometry([primary: (0, 900)], top: 400).sample())
        XCTAssertEqual(long.primary.relativeY, -400)
    }

    @MainActor func testNearestVisibleContentWhenGuideFallsInSpacing() async throws {
        let geometry = geometry([row("above"): (0, 10), row("below"): (38, 20)])
        XCTAssertEqual(geometry.sample()?.primary.marker, row("below"))
    }

    @MainActor func testRepeatedHintAndTailStreamingKeepFrozenSample() async throws {
        let before = snapshot([message("original"), message("stream")], hint: "original")
        let page = snapshot([message("older"), message("original"), message("stream")], hint: "original")
        let previous = ChatReadingHistoryHead(before)
        let head = ChatReadingHistoryHead(page)
        XCTAssertEqual(head.prependHint(after: previous, in: page), "original")
        XCTAssertNil(head.prependHint(after: head, in: page))
        let stream = snapshot([message("older"), message("original"), message("stream", text: "more")],
                              hint: "original")
        XCTAssertNil(ChatReadingHistoryHead(stream).prependHint(after: head, in: stream))

        let original = row("original")
        let state = ChatReadingAnchorState()
        state.record(geometry([original: (-80, 260)]))
        XCTAssertNil(state.sample)
        state.followChanged(isFollowing: false)
        state.historyPrepended(hint: "original")
        state.record(geometry([original: (240, 260)]))
        let sample = try XCTUnwrap(state.sample)
        XCTAssertEqual(sample.resolve(in: page, geometry: geometry([original: (240, 260)]),
                                      prependHint: state.prependHint),
                       .position(.init(marker: original, relativeY: -80)))
        XCTAssertEqual(sample.resolve(in: page, geometry: geometry([:]), prependHint: state.prependHint),
                       .materialize(rowID: "original"))
    }

    @MainActor func testRegroupedToolWinsOverSurvivingFormerParent() async throws {
        let original = member("call-2", in: "call-1")
        let sample = try XCTUnwrap(geometry([
            row("call-1"): (0, 120), header("call-1"): (0, 20),
            original: (25, 30), row("next"): (140, 20),
        ]).sample())
        XCTAssertEqual(sample.primary.marker, original)
        let updated = snapshot([group("call-1", ["call-1"]), group("earlier", ["earlier", "call-2"]),
                                message("next")])
        let regrouped = member("call-2", in: "earlier")
        let current = geometry([header("call-1"): (0, 20), row("earlier"): (25, 90),
                                 header("earlier"): (25, 20), regrouped: (90, 20)])
        XCTAssertEqual(sample.resolve(in: updated, geometry: current, prependHint: nil),
                       .position(.init(marker: regrouped, relativeY: 25)))

        let collapsed = geometry([row("earlier"): (50, 25), header("earlier"): (50, 25)])
        XCTAssertEqual(sample.resolve(in: updated, geometry: collapsed, prependHint: nil),
                       .position(.init(marker: header("earlier"), relativeY: 25)))
        XCTAssertEqual(sample.resolve(in: updated, geometry: geometry([row("next"): (10, 20)]),
                                      prependHint: nil), .materialize(rowID: "earlier"))
    }

    func testReusedHintDetectsEarlierOperationMergedIntoLeadingGroup() {
        let before = snapshot([group("first", ["first", "second"])], hint: "first")
        let merged = snapshot([group("older", ["older", "first", "second"])], hint: "first")
        XCTAssertEqual(ChatReadingHistoryHead(merged).prependHint(after: .init(before), in: merged), "first")

        let replacement = snapshot([group("replacement", ["replacement"])], hint: "first")
        XCTAssertNil(ChatReadingHistoryHead(replacement).prependHint(after: .init(before), in: replacement))
    }

    @MainActor func testDeletionTriesNextThenPreviousThenPrependHintWithoutTailFallback() async throws {
        let original = member("deleted", in: "group")
        let sample = try XCTUnwrap(geometry([
            header("group"): (-14, 30), original: (20, 40),
            row("next-1"): (70, 20), row("next-2"): (105, 20),
        ]).sample())
        let current = geometry([header("group"): (0, 30), row("next-2"): (50, 20),
                                 row("hint"): (64, 20), row("tail"): (90, 20)])
        let group = group("group", ["group"])
        let next = snapshot([group, message("next-2"), message("hint"), message("tail")])
        XCTAssertEqual(sample.resolve(in: next, geometry: current, prependHint: "hint"),
                       .position(.init(marker: row("next-2"), relativeY: 105)))
        let previous = snapshot([group, message("hint"), message("tail")])
        XCTAssertEqual(sample.resolve(in: previous, geometry: current, prependHint: "hint"),
                       .position(.init(marker: header("group"), relativeY: -14)))
        let evicted = snapshot([message("hint"), message("tail")])
        XCTAssertEqual(sample.resolve(in: evicted, geometry: current, prependHint: "hint"),
                       .position(.init(marker: row("hint"), relativeY: 0)))
        XCTAssertEqual(sample.resolve(in: evicted, geometry: current, prependHint: "missing"),
                       .keepOffset)
    }

    @MainActor func testOpeningContextResolvesDirectlyAndCanBeMaterialized() async throws {
        let context = ChatOpeningContext(id: "context", label: "Objective", text: "Instructions")
        let geometry = geometry([row(context.id): (-12, 90)])
        let sample = try XCTUnwrap(geometry.sample())
        let current = snapshot([message("reply")], context: context)
        XCTAssertEqual(sample.resolve(in: current, geometry: geometry, prependHint: nil),
                       .position(.init(marker: row(context.id), relativeY: -12)))
        XCTAssertEqual(sample.resolve(in: current, geometry: .init(), prependHint: nil),
                       .materialize(rowID: context.id))
        XCTAssertEqual(sample.resolve(in: snapshot([]), geometry: .init(), prependHint: nil), .keepOffset)
    }

    @MainActor func testMovementFollowingNavigationAndReplacementInvalidateDelayedWork() async throws {
        let original = geometry([row("first"): (0, 60)])
        let moved = geometry([row("second"): (0, 60)])
        let state = ChatReadingAnchorState()
        state.followChanged(isFollowing: false)
        state.record(original)
        let earlier = try XCTUnwrap(state.beginRestoration())
        let pending = try XCTUnwrap(state.beginRestoration())
        XCTAssertFalse(state.isCurrent(earlier))
        XCTAssertTrue(state.isCurrent(pending))

        state.movementChanged(isMoving: true)
        state.record(moved)
        XCTAssertNil(state.beginRestoration())
        state.settle(pending, geometry: original)
        state.movementChanged(isMoving: false)
        XCTAssertEqual(state.sample?.primary.marker, row("second"))

        let followed = try XCTUnwrap(state.beginRestoration())
        state.followChanged(isFollowing: true)
        XCTAssertFalse(state.isCurrent(followed))
        XCTAssertNil(state.sample)
        state.followChanged(isFollowing: false)
        state.record(original)
        let navigated = try XCTUnwrap(state.beginRestoration())
        state.invalidate()
        XCTAssertFalse(state.isCurrent(navigated))
        XCTAssertNil(state.sample)
        let replacement = ChatReadingAnchorState()
        replacement.followChanged(isFollowing: false)
        replacement.record(original)
        XCTAssertNotNil(replacement.beginRestoration())
        XCTAssertFalse(replacement.isCurrent(navigated))
    }

    @MainActor func testOnlyCurrentSettlementCanReplaceFrozenSample() async throws {
        let state = ChatReadingAnchorState()
        state.followChanged(isFollowing: false)
        state.record(geometry([row("before"): (0, 60)]))
        let pending = try XCTUnwrap(state.beginRestoration())
        let settled = geometry([row("after"): (10, 60)])
        state.record(settled)
        XCTAssertEqual(state.sample?.primary.marker, row("before"))
        state.settle(pending, geometry: settled)
        XCTAssertEqual(state.sample?.primary.marker, row("after"))
        XCTAssertFalse(state.isCurrent(pending))
    }

    @MainActor func testUnsettledRestorationKeepsTheOriginalSampleForLateGeometry() throws {
        let state = ChatReadingAnchorState()
        state.followChanged(isFollowing: false)
        state.record(geometry([row("before"): (-12, 100)]))
        let original = try XCTUnwrap(state.sample)
        let earlier = try XCTUnwrap(state.beginRestoration())
        let current = try XCTUnwrap(state.beginRestoration())
        state.historyPrepended(hint: "before")

        state.finishWithoutSettlement(earlier)
        XCTAssertTrue(state.isCurrent(current))
        XCTAssertEqual(state.prependHint, "before")

        state.finishWithoutSettlement(current)
        state.record(geometry([row("different"): (0, 60)]))
        XCTAssertFalse(state.isCurrent(current))
        XCTAssertNil(state.prependHint)
        XCTAssertEqual(state.sample, original)
        XCTAssertNotNil(state.beginRestoration())
    }

    private func geometry(
        _ items: [ChatReadingMarker: (CGFloat, CGFloat)], top: CGFloat = 0
    ) -> ChatReadingGeometry {
        .init(frames: items.mapValues { y, height in CGRect(x: 0, y: y, width: 100, height: height) },
              viewport: CGRect(x: 0, y: top, width: 100, height: 150))
    }

    private func snapshot(
        _ entries: [ChatEntry], hint: String? = nil, context: ChatOpeningContext? = nil
    ) -> ChatSnapshot {
        ChatSnapshot(conversationID: "conversation", phase: .idle, openingContext: context,
                     turns: [.init(id: "turn", entries: entries)],
                     paging: .init(tailID: entries.last?.id, prependAnchorID: hint),
                     input: .composer(.init()))
    }

    private func message(_ id: String, text: String = "") -> ChatEntry {
        .message(.init(id: id, role: .assistant, text: text))
    }

    private func group(_ id: String, _ members: [String]) -> ChatEntry {
        .activity(.init(id: id, tools: members.map {
            .init(id: $0, name: "test", status: .succeeded)
        }))
    }

    private func row(_ id: String) -> ChatReadingMarker { .init(rowID: id, location: .row) }
    private func header(_ id: String) -> ChatReadingMarker { .init(rowID: id, location: .header) }
    private func member(_ id: String, in rowID: String) -> ChatReadingMarker {
        .init(rowID: rowID, location: .member(id))
    }
}
