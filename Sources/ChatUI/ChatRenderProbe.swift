import Foundation
import os

/// Measurement hooks for the Markdown renderer, for the gallery's streaming
/// replay and a host's own benchmarks. Not part of ChatKit's interface: it is
/// reached only through `@_spi(ChatReplay) import ChatUI`, and may change in
/// any release.
///
/// Off by default. While `sink` is nil every hook is one load and a branch,
/// and the renderer does exactly what it does without them. Once a sink is
/// set, each stage is timed, reported to it on the main actor, and marked as
/// an interval in the "ChatMarkdown" signpost category for Instruments.
@_spi(ChatReplay)
public enum ChatRenderProbe {
    public enum Stage: String, CaseIterable, Sendable {
        /// `ChatMarkdown.blocks(from:)` over a whole message, on the main
        /// actor: a message's first content, shown in the update that
        /// brought it.
        case parse
        /// The same parse of a later snapshot, off the main actor. Reported
        /// on the main actor once it is done; it took no main-thread time.
        case backgroundParse
        /// Matching a parsed snapshot's blocks to the ones shown, on the
        /// main actor, before they are drawn.
        case commit
        /// `ChatMarkdown.inline(_:)` for one paragraph, item, heading or cell.
        case inline
        /// Comparing a text view's new source with the one it shows.
        case compare
        /// Building the attributed string a text view is given.
        case attributed
        /// Assigning that string to the `UITextView`.
        case assign
        /// Answering SwiftUI's size proposal for a text view.
        case sizing
        /// The text view laying out its own text.
        case textLayout
    }

    public struct Event: Sendable {
        public let stage: Stage
        /// When the stage began, in `DispatchTime` uptime nanoseconds.
        public let start: UInt64
        public let duration: UInt64
        /// The size of the input: UTF-8 bytes for parse and inline, UTF-16
        /// units for the text view stages.
        public let size: Int
        /// The text view involved, for the text view stages.
        public let view: ObjectIdentifier?
    }

    /// Receives every measured stage. Set and cleared on the main actor.
    public static var sink: ((Event) -> Void)?

    /// Receives exactly what a code block's Copy put on the pasteboard.
    public static var copied: ((String) -> Void)?

    /// Receives the UTF-8 size of each snapshot a message starts showing,
    /// on the main actor, in the update that draws it. Independent of
    /// `sink`, so it costs one call per commit when timings are off.
    public static var committed: ((Int) -> Void)?

    private static let signposter = OSSignposter(subsystem: "dev.cooperativ.chatkit", category: "ChatMarkdown")

    @inline(__always)
    static func measure<T>(_ stage: Stage, size: @autoclosure () -> Int, view: AnyObject? = nil, _ work: () -> T) -> T {
        guard let sink else { return work() }
        let state = begin(stage)
        let start = DispatchTime.now().uptimeNanoseconds
        let result = work()
        let finish = DispatchTime.now().uptimeNanoseconds
        end(stage, state)
        sink(Event(stage: stage, start: start, duration: finish - start, size: size(), view: view.map(ObjectIdentifier.init)))
        return result
    }

    /// A stage timed elsewhere, such as off the main actor.
    static func report(_ stage: Stage, duration: UInt64, size: Int) {
        guard let sink else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        signposter.emitEvent("backgroundParse")
        sink(Event(stage: stage, start: now &- duration, duration: duration, size: size, view: nil))
    }

    private static func begin(_ stage: Stage) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return switch stage {
        case .parse: signposter.beginInterval("parse", id: id)
        case .backgroundParse: signposter.beginInterval("backgroundParse", id: id)
        case .commit: signposter.beginInterval("commit", id: id)
        case .inline: signposter.beginInterval("inline", id: id)
        case .compare: signposter.beginInterval("compare", id: id)
        case .attributed: signposter.beginInterval("attributed", id: id)
        case .assign: signposter.beginInterval("assign", id: id)
        case .sizing: signposter.beginInterval("sizing", id: id)
        case .textLayout: signposter.beginInterval("textLayout", id: id)
        }
    }

    private static func end(_ stage: Stage, _ state: OSSignpostIntervalState) {
        switch stage {
        case .parse: signposter.endInterval("parse", state)
        case .backgroundParse: signposter.endInterval("backgroundParse", state)
        case .commit: signposter.endInterval("commit", state)
        case .inline: signposter.endInterval("inline", state)
        case .compare: signposter.endInterval("compare", state)
        case .attributed: signposter.endInterval("attributed", state)
        case .assign: signposter.endInterval("assign", state)
        case .sizing: signposter.endInterval("sizing", state)
        case .textLayout: signposter.endInterval("textLayout", state)
        }
    }
}
