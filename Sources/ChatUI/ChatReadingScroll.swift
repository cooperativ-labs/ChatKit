import ChatCore
import SwiftUI

/// Offset and limits share a coordinate system in which zero is the
/// unobscured top of the content.
struct ChatReadingScrollMetrics: Equatable {
    let offset: CGPoint
    let maximumY: CGFloat
    let viewportSize: CGSize
    let topInset: CGFloat

    func targetY(delta: CGFloat) -> CGFloat {
        min(max(offset.y + delta, 0), maximumY)
    }

    /// Whether the offset went up the transcript, away from the tail, since
    /// `previous`. Content shrinking under a reader at the tail lowers the
    /// offset too, as does the end of a bounce. Both stop at the tail, which
    /// is anywhere within the follow threshold.
    func movedTowardHistory(since previous: Self) -> Bool {
        let change = offset.y - min(previous.offset.y, previous.maximumY)
        guard change < -0.5, offset.y < maximumY - ChatTailFollowState.defaultThreshold else { return false }
        // Rows above the viewport were measured again: the offset and the
        // end of the content moved together.
        return abs(change - (maximumY - previous.maximumY)) > 0.5
    }

    /// Whether the end of the content came up and took the offset with it.
    func wasClamped(since previous: Self) -> Bool {
        maximumY < previous.maximumY - 0.5 && offset.y >= maximumY - 0.5
    }
}

@MainActor
final class ChatReadingScroll {
    var metrics: ChatReadingScrollMetrics? {
        didSet {
            guard let metrics, let oldValue, metrics.offset.y != oldValue.offset.y else { return }
            isHeadingToHistory = metrics.movedTowardHistory(since: oldValue)
        }
    }
    /// The direction of the last change of offset.
    private(set) var isHeadingToHistory = false
    var refreshMetrics: (() -> Void)?
    var move: ((CGFloat) -> Void)?
    var platformIsTracking = false
    var platformIsMoving = false
    var gestureIsMoving = false
    /// Whether UIKit is animating the offset, whoever asked.
    var scrollViewIsAnimating: (() -> Bool)?
    /// A scroll for the reader that no gesture or scroll phase reports: a
    /// tap on the status bar, for one.
    private(set) var isScrollingForReader = false
    private var readerScroll: Task<Void, Never>?
    private var onReaderMovement: (() -> Void)?
    /// A scroll to the tail was skipped because the reader was moving.
    var owesTailScroll = false
    var isUserMoving: Bool { platformIsMoving || gestureIsMoving || isScrollingForReader }
    var isMoving: Bool { platformIsTracking || isUserMoving }
    var canRestore: Bool { move != nil && metrics != nil }

    private var geometry = ChatReadingGeometry()
    private var previousGeometry = ChatReadingGeometry()
    private var previousMetrics: ChatReadingScrollMetrics?
    private var previousText: ChatReadingText.Position?
    private var previousLineY: CGFloat?
    private var work: Task<Void, Never>?
    private var evaluate: (() -> Void)?
    private var request: UUID?
    private var materialized = false
    private var corrections = 0
    private var lastTarget: CGFloat?
    private var recentMove: (startY: CGFloat, expires: ContinuousClock.Instant)?
    private var feedback: Feedback?
    private var feedbackTimeout: Task<Void, Never>?

    private struct Feedback {
        let marker: ChatReadingMarker
        let frame: CGRect?
        let viewport: CGRect
        let lineY: CGFloat?

        func arrived(in geometry: ChatReadingGeometry, lineY current: CGFloat?) -> Bool {
            geometry.frames[marker] != frame || geometry.viewport != viewport || current != lineY
        }
    }

    func record(_ geometry: ChatReadingGeometry) {
        self.geometry = geometry
    }

    /// Notices a scroll that UIKit runs for the reader, and reports its
    /// start and its end like those of a drag.
    func observeReaderScroll(isFollowing: Bool, onMovement: @escaping () -> Void) {
        // The end is reported to the newest view, which has the newest rows.
        onReaderMovement = onMovement
        guard !isScrollingForReader, scrollViewIsAnimating?() == true else { return }
        // UIKit animates the transcript's own scrolls too. Those are made
        // only while following, and only head for the tail.
        guard !isFollowing || isHeadingToHistory else { return }
        isScrollingForReader = true
        onMovement()
        readerScroll = Task { [weak self] in
            var stillFrames = 0
            // The last position is published a frame after the animation.
            while stillFrames < 2 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                stillFrames = scrollViewIsAnimating?() == true ? 0 : stillFrames + 1
            }
            guard let self else { return }
            isScrollingForReader = false
            onReaderMovement?()
        }
    }

    /// The transcript is about to scroll to the tail. Where the reader was
    /// last heading says nothing about that animation.
    func willScrollToTail() {
        isHeadingToHistory = false
    }

    func stopObservingReaderScroll() {
        readerScroll?.cancel()
        readerScroll = nil
        onReaderMovement = nil
        isScrollingForReader = false
    }

    func cancel() {
        work?.cancel()
        work = nil
        evaluate = nil
        recentMove = nil
        clearRequest()
    }

    func enqueue(
        reading: ChatReadingAnchorState,
        snapshot: ChatSnapshot,
        realize: @escaping (String) -> Void,
        reportTail: @escaping (ChatReadingGeometry) -> Void
    ) {
        evaluate = { [weak self] in
            self?.restore(reading: reading, snapshot: snapshot, realize: realize, reportTail: reportTail)
        }
        schedule()
    }

    private func schedule() {
        guard work == nil else { return }
        work = Task { [weak self] in
            // Read preferences and platform offsets together on the next
            // layout pass. Leave a frame between a write and its feedback.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            work = nil
            let evaluate = evaluate
            self.evaluate = nil
            evaluate?()
        }
    }

    private func restore(
        reading: ChatReadingAnchorState,
        snapshot: ChatSnapshot,
        realize: @escaping (String) -> Void,
        reportTail: @escaping (ChatReadingGeometry) -> Void
    ) {
        refreshMetrics?()
        let prior = previousGeometry
        let priorMetrics = previousMetrics
        defer {
            previousGeometry = geometry
            previousMetrics = metrics
        }
        if let request, !reading.isCurrent(request) { clearRequest() }
        guard let metrics, let move, !isMoving, !geometry.viewport.isEmpty, let sample = reading.sample else {
            reportTail(geometry)
            return
        }
        let textFrame = sample.text.flatMap { ChatReadingText.resolve($0, in: geometry) }
        let lineY = sample.text.flatMap { position in
            textFrame?.rectAt(position.offset)?.minY
        }
        let priorLineY = previousText == sample.text ? previousLineY : nil
        previousText = sample.text
        previousLineY = lineY
        if let feedback {
            // The offset can be published before the row preferences from
            // that layout pass. A residual using the old frame would apply
            // the same displacement twice.
            guard feedback.arrived(in: geometry, lineY: lineY) else { return }
            clearFeedback()
        }
        let resolution = sample.resolve(in: snapshot, geometry: geometry, prependHint: reading.prependHint)
        let retainsMarker = switch resolution {
        case .position(let position): position.marker == sample.primary.marker
        case .materialize(let rowID): rowID == sample.primary.marker.rowID
        case .keepOffset: false
        }
        var correctionRewound = false
        if retainsMarker, request == nil, reading.prependHint == nil, let priorMetrics,
           prior.viewport == geometry.viewport, priorMetrics.viewportSize == metrics.viewportSize,
           priorMetrics.topInset == metrics.topInset,
           abs(priorMetrics.offset.y - metrics.offset.y) > 0.5,
           !metrics.wasClamped(since: priorMetrics) {
            // An offset change that left the content in place also covers
            // accessibility scrolls and selection auto-scroll, which need
            // not have a drag gesture. The length of the content proves
            // nothing: scrolling a lazy stack measures new rows, and a reply
            // streams in below.
            let marker = sample.primary.marker
            let documentShift: CGFloat
            if let lineY, let priorLineY {
                documentShift = lineY - priorLineY + metrics.offset.y - priorMetrics.offset.y
            } else if let current = geometry.frames[marker], let previous = prior.frames[marker] {
                documentShift = current.minY - previous.minY + metrics.offset.y - priorMetrics.offset.y
            } else {
                // The anchor is no longer laid out. Only an unchanged length
                // then says that nothing moved it.
                documentShift = metrics.maximumY - priorMetrics.maximumY
            }
            if abs(documentShift) < 0.5 {
                // Lazy layout can restore the offset it held just before our
                // point write, even after the anchor briefly reaches its guide.
                // Retry this specific rewind once. Other offset-only motion
                // still rebases immediately for accessibility and selection.
                if let recentMove, ContinuousClock.now < recentMove.expires,
                   abs(metrics.offset.y - recentMove.startY) < 0.5 {
                    correctionRewound = true
                    self.recentMove = nil
                } else {
                    reading.rebase(geometry)
                    reportTail(geometry)
                    return
                }
            }
        }

        switch resolution {
        case .materialize(let row) where !materialized:
            guard begin(reading) else { return }
            materialized = true
            awaitFeedback(for: .init(rowID: row, location: .row), reading: reading)
            withoutAnimation { realize(row) }
        case .position(let position):
            guard let frame = geometry.frames[position.marker] else { return }
            var delta = frame.minY - geometry.viewport.minY - position.relativeY
            var verifiedText: ChatReadingText.Position?
            if let text = sample.text, let lineY, let textFrame, position.marker.itemID == text.marker.rowID {
                delta = lineY - geometry.viewport.minY - text.relativeY
                verifiedText = .init(marker: textFrame.marker, source: textFrame.source,
                                     offset: text.offset, relativeY: text.relativeY)
            }
            let target = metrics.targetY(delta: delta)
            let wroteTarget = lastTarget.map { abs($0 - target) < 0.5 } ?? false
            guard abs(target - metrics.offset.y) > 0.5, corrections < 2, !wroteTarget else {
                if abs(target - metrics.offset.y) > 0.5, let request {
                    finishWithoutSettlement(request, reading: reading)
                    return
                }
                // Keep the character across multiple reflows. Sampling the
                // new visual line again could choose a different character.
                settle(reading, preserving: abs(delta) <= 0.5 ? verifiedText : nil, reportTail: reportTail)
                return
            }
            guard begin(reading) else { return }
            corrections += 1
            lastTarget = target
            if !correctionRewound {
                recentMove = (metrics.offset.y, ContinuousClock.now.advanced(by: .milliseconds(350)))
            }
            awaitFeedback(for: position.marker, lineY: lineY, reading: reading)
            withoutAnimation { move(target) }
        case .materialize:
            if let request { finishWithoutSettlement(request, reading: reading) }
        case .keepOffset:
            if request == nil { _ = begin(reading) }
            settle(reading, reportTail: reportTail)
            return
        }
    }

    private func awaitFeedback(
        for marker: ChatReadingMarker,
        lineY: CGFloat? = nil,
        reading: ChatReadingAnchorState
    ) {
        feedback = Feedback(marker: marker, frame: geometry.frames[marker], viewport: geometry.viewport, lineY: lineY)
        guard let request else { return }
        feedbackTimeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, reading.isCurrent(request) else { return }
            finishWithoutSettlement(request, reading: reading)
        }
    }

    private func finishWithoutSettlement(_ request: UUID, reading: ChatReadingAnchorState) {
        // Lazy layout can publish the anchor after the write budget expires.
        // Keep the original reading position for the next layout update.
        reading.finishWithoutSettlement(request)
        clearRequest()
    }

    private func begin(_ reading: ChatReadingAnchorState) -> Bool {
        if request == nil { request = reading.beginRestoration() }
        return request != nil
    }

    private func settle(
        _ reading: ChatReadingAnchorState, preserving text: ChatReadingText.Position? = nil,
        reportTail: (ChatReadingGeometry) -> Void
    ) {
        if let request { reading.settle(request, geometry: geometry, preserving: text) }
        else if reading.prependHint != nil { reading.rebase(geometry) }
        clearRequest()
        reportTail(geometry)
    }

    private func clearRequest() {
        clearFeedback()
        request = nil
        materialized = false
        corrections = 0
        lastTarget = nil
    }

    private func clearFeedback() {
        feedback = nil
        feedbackTimeout?.cancel()
        feedbackTimeout = nil
    }

    private func withoutAnimation(_ action: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        // Dynamic row sizes have already been accounted for by the anchor.
        if #available(iOS 18, macOS 15, *) { transaction.scrollContentOffsetAdjustmentBehavior = .disabled }
        withTransaction(transaction, action)
    }
}

extension View {
    @ViewBuilder
    func chatReadingScroll(_ scroll: ChatReadingScroll, onMovement: @escaping () -> Void) -> some View {
        if #available(iOS 18, macOS 15, *) {
            modifier(ChatNativeReadingScroll(scroll: scroll, onMovement: onMovement))
        } else {
            self
        }
    }
}

@available(iOS 18, macOS 15, *)
private struct ChatNativeReadingScroll: ViewModifier {
    let scroll: ChatReadingScroll
    let onMovement: () -> Void
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: ChatReadingScrollMetrics.self) { geometry in
                let insets = geometry.contentInsets
                return ChatReadingScrollMetrics(
                    offset: CGPoint(x: geometry.contentOffset.x + insets.leading,
                                    y: geometry.contentOffset.y + insets.top),
                    // Unlike a UIKit bounds, the container leaves out the insets.
                    maximumY: max(0, geometry.contentSize.height - geometry.containerSize.height),
                    viewportSize: geometry.containerSize,
                    topInset: insets.top
                )
            } action: { _, metrics in
                scroll.metrics = metrics
            }
            .onScrollPhaseChange { _, phase in
                scroll.platformIsTracking = phase == .tracking
                scroll.platformIsMoving = phase == .interacting || phase == .decelerating
                onMovement()
            }
            .onAppear { [weak scroll, $position] in
                scroll?.move = { [weak scroll] y in
                    guard let scroll, !scroll.isMoving, let x = scroll.metrics?.offset.x else { return }
                    var update = $position.wrappedValue
                    update.scrollTo(x: x, y: y)
                    $position.wrappedValue = update
                }
            }
            .onDisappear {
                scroll.move = nil
                scroll.metrics = nil
            }
    }
}

#if os(iOS)
import UIKit

/// Mounted in the vertical content, as a sibling of the rows. Its nearest
/// enclosing scroll view can only be the transcript, even inside a host scroller.
///
/// Before iOS 18 this drives the position as well. Later it only says when
/// UIKit animates the offset, which SwiftUI's scroll phases leave out for a
/// tap on the status bar.
struct ChatPlatformReadingScroll: UIViewRepresentable {
    let scroll: ChatReadingScroll
    let drivesPosition: Bool
    let onMovement: () -> Void

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.scroll = scroll
        marker.drivesPosition = drivesPosition
        marker.onMovement = onMovement
        marker.connect()
    }

    static func dismantleUIView(_ marker: Marker, coordinator: ()) {
        marker.disconnect()
    }

    final class Marker: UIView {
        weak var scroll: ChatReadingScroll?
        var drivesPosition = false
        var onMovement: (() -> Void)?
        private weak var transcript: UIScrollView?
        private var motionLink: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { disconnect() }
            else { connect() }
        }

        func connect() {
            guard window != nil, let scroll else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard let transcript = ancestor as? UIScrollView, self.transcript !== transcript else { return }
            disconnect()
            self.transcript = transcript
            if #available(iOS 17.4, *) {
                scroll.scrollViewIsAnimating = { [weak transcript] in transcript?.isScrollAnimating == true }
            }
            guard drivesPosition else { return }
            scroll.move = { [weak self, weak transcript] y in
                guard let self, let transcript, self.isDescendant(of: transcript),
                      self.window != nil, !self.dragging(transcript),
                      self.scroll?.isMoving == false else { return }
                let insets = transcript.adjustedContentInset
                let maximum = max(-insets.top, transcript.contentSize.height - transcript.bounds.height + insets.bottom)
                transcript.setContentOffset(
                    CGPoint(x: transcript.contentOffset.x, y: min(max(y - insets.top, -insets.top), maximum)),
                    animated: false
                )
            }
            transcript.panGestureRecognizer.addTarget(self, action: #selector(observeMotion))
            scroll.refreshMetrics = { [weak self] in self?.measure() }
            measure()
        }

        private func measure() {
            guard let transcript else { return }
            let insets = transcript.adjustedContentInset
            scroll?.metrics = ChatReadingScrollMetrics(
                offset: CGPoint(x: transcript.contentOffset.x + insets.left, y: transcript.contentOffset.y + insets.top),
                maximumY: max(0, transcript.contentSize.height + insets.top + insets.bottom - transcript.bounds.height),
                viewportSize: transcript.bounds.size,
                topInset: insets.top
            )
        }

        private func dragging(_ transcript: UIScrollView) -> Bool {
            transcript.isTracking || transcript.isDragging || transcript.isDecelerating
                || transcript.panGestureRecognizer.state == .began
                || transcript.panGestureRecognizer.state == .changed
        }

        @objc private func observeMotion() {
            guard let transcript, let scroll else { return }
            let moving = dragging(transcript)
            if moving != scroll.platformIsMoving {
                scroll.platformIsMoving = moving
                onMovement?()
            }
            if moving, motionLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(observeMotion))
                motionLink = link
                link.add(to: .main, forMode: .common)
            } else if !moving {
                motionLink?.invalidate()
                motionLink = nil
            }
        }

        func disconnect() {
            motionLink?.invalidate()
            motionLink = nil
            transcript?.panGestureRecognizer.removeTarget(self, action: #selector(observeMotion))
            transcript = nil
            scroll?.scrollViewIsAnimating = nil
            guard drivesPosition else { return }
            scroll?.move = nil
            scroll?.metrics = nil
            scroll?.refreshMetrics = nil
            scroll?.platformIsMoving = false
        }
    }
}
#endif
