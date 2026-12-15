import QuartzCore
import UIKit

/// Reads rendered glyph geometry directly from UIKit. The transcript's
/// preferences, anchors and restoration code are not consulted.
@MainActor
final class ReadingDriftProbe: NSObject {
    struct Frame: Encodable {
        let milliseconds: Double
        let generation: Int
        let target: String
        let identityFound: Bool
        let lineTop: CGFloat?
        let readingCharacterTop: CGFloat?
        let viewport: CGRect
        let offset: CGPoint
        let nestedOffsetX: CGFloat?
        let minimumY: CGFloat
        let maximumY: CGFloat
        let visible: Bool
        let font: String?
        let pointSize: CGFloat?

        var relativeY: CGFloat? { lineTop.map { $0 - viewport.minY } }

        func clampResidual(from reference: CGFloat) -> CGFloat? {
            relativeY.map { y in
                let desired = offset.y + y - reference
                return desired - min(max(desired, minimumY), maximumY)
            }
        }
    }

    weak var window: UIWindow?
    weak var activityView: UIView?
    private weak var transcript: UIScrollView?
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var generation: () -> Int = { 0 }
    private(set) var readingCharacterOffset: Int?
    private(set) var frames: [Frame] = []
    private(set) var unavailableFrameTimes: [Double] = []
    let marker: String

    init(marker: String) { self.marker = marker }

    func read(milliseconds: Double = 0, generation: Int = 0, target: String? = nil) -> Frame? {
        guard let window else { return nil }
        let target = target ?? marker
        let activity = target == ReadingDriftFixture.activityMarker && activityView?.window === window
            ? activityView : nil
        let match = target == ReadingDriftFixture.activityMarker ? nil : find(in: window, target: target)
        if let measuredView: UIView = activity ?? match?.view, let enclosing = verticalScroll(above: measuredView) {
            transcript = enclosing
        }
        guard let transcript, transcript.window === window else { return nil }
        let insets = transcript.adjustedContentInset
        let viewport = transcript.convert(transcript.bounds.inset(by: insets), to: window)
            .intersection(window.bounds.inset(by: window.safeAreaInsets))
        guard !viewport.isNull, !viewport.isEmpty else { return nil }

        var line = activity.map { $0.convert($0.bounds, to: window) }
        var readingCharacterTop: CGFloat?
        var font: UIFont?
        if let (view, range) = match, view.isDescendant(of: transcript),
           let begin = view.position(from: view.beginningOfDocument, offset: range.location),
           let end = view.position(from: begin, offset: 1),
           let character = view.textRange(from: begin, to: end),
           let rect = view.selectionRects(for: character).first(where: { !$0.rect.isEmpty })?.rect {
            line = view.convert(rect, to: window)
            font = view.attributedText.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            if target == ReadingDriftFixture.proseMarker, let offset = readingCharacterOffset,
               let start = view.position(from: view.beginningOfDocument, offset: offset),
               let end = view.position(from: start, offset: 1),
               let character = view.textRange(from: start, to: end),
               let leadingRect = view.selectionRects(for: character).first(where: { !$0.rect.isEmpty })?.rect {
                readingCharacterTop = view.convert(leadingRect, to: window).minY
            }
        }

        let minimum = -insets.top
        return Frame(milliseconds: milliseconds, generation: generation, target: target,
                     identityFound: activity != nil || match != nil,
                     lineTop: line?.minY, readingCharacterTop: readingCharacterTop,
                     viewport: viewport, offset: transcript.contentOffset,
                     nestedOffsetX: match.flatMap { horizontalScroll(above: $0.view, before: transcript)?.contentOffset.x },
                     minimumY: minimum,
                     maximumY: max(minimum, transcript.contentSize.height - transcript.bounds.height + insets.bottom),
                     visible: line.map { $0.minY >= viewport.minY && $0.maxY <= viewport.maxY } ?? false,
                     font: font?.fontName, pointSize: font?.pointSize)
    }

    /// Identify the first glyph of the marked visual line independently of
    /// the transcript's hit test. The fixture keeps this text block intact.
    func identifyReadingCharacter() {
        guard marker == ReadingDriftFixture.proseMarker, let window,
              let (view, range) = find(in: window, target: marker),
              let lineTop = read()?.lineTop else { return }
        var first = range.location
        while first > 0 {
            guard let start = view.position(from: view.beginningOfDocument, offset: first - 1),
                  let end = view.position(from: start, offset: 1),
                  let character = view.textRange(from: start, to: end),
                  let rect = view.selectionRects(for: character).first(where: { !$0.rect.isEmpty })?.rect,
                  abs(view.convert(rect, to: window).minY - lineTop) < 0.5 else { break }
            first -= 1
        }
        readingCharacterOffset = first
    }

    func settledHorizontalOffset() -> CGFloat? {
        guard let window, let transcript, let match = find(in: window, target: marker),
              let scroll = horizontalScroll(above: match.view, before: transcript),
              !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return nil }
        let minimum = -scroll.adjustedContentInset.left
        let maximum = max(minimum, scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right)
        let offset = scroll.contentOffset.x
        return (minimum - 0.5...maximum + 0.5).contains(offset) ? offset : nil
    }

    /// The one allowed viewport write is fixture setup, before recording.
    func positionAtGuide() -> Bool {
        let frame = read()
        // The fence can already be materialized while its preceding rows
        // are lazy. Bring the closest materialized neighbor into view first.
        let setup: Frame?
        let guide: CGFloat
        if frame?.lineTop != nil {
            setup = frame
            guide = 32
        } else if marker == ReadingDriftFixture.activityMarker,
                  let prose = read(target: ReadingDriftFixture.proseMarker), prose.lineTop != nil {
            setup = prose
            guide = min(300, prose.viewport.height * 0.6)
        } else {
            setup = read(target: "LINE_001")
            guide = 32
        }
        guard let frame = setup, let relativeY = frame.relativeY, let transcript else { return false }
        let desired = frame.offset.y + relativeY - guide
        guard (frame.minimumY...frame.maximumY).contains(desired) else { return false }
        transcript.setContentOffset(CGPoint(x: frame.offset.x, y: desired), animated: false)
        return true
    }

    func startRecording(generation: @escaping () -> Int) {
        stopRecording()
        frames = []
        unavailableFrameTimes = []
        self.generation = generation
        start = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(sample))
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    func stopRecording() {
        link?.invalidate()
        link = nil
        generation = { 0 }
    }

    var elapsed: Double { (CACurrentMediaTime() - start) * 1_000 }

    @objc private func sample() {
        let time = elapsed
        if let frame = read(milliseconds: time, generation: generation()) {
            frames.append(frame)
        } else {
            unavailableFrameTimes.append(time)
        }
    }

    private func find(in view: UIView, target: String) -> (view: UITextView, range: NSRange)? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let text = view as? UITextView, !text.isEditable, let string = text.attributedText?.string {
            let range = (string as NSString).range(of: target)
            if range.location != NSNotFound { return (text, range) }
        }
        return view.subviews.lazy.compactMap { self.find(in: $0, target: target) }.first
    }

    private func verticalScroll(above view: UIView) -> UIScrollView? {
        var ancestor = view.superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView,
               scroll.contentSize.height > scroll.bounds.height + 1,
               !scroll.alwaysBounceHorizontal {
                return scroll
            }
            ancestor = current.superview
        }
        return nil
    }

    private func horizontalScroll(above view: UIView, before transcript: UIScrollView) -> UIScrollView? {
        var ancestor = view.superview
        while let current = ancestor, current !== transcript {
            if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 {
                return scroll
            }
            ancestor = current.superview
        }
        return nil
    }
}
