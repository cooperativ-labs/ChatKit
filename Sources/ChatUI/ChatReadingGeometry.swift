import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ChatReadingGeometryKey: PreferenceKey {
    static var defaultValue: ChatReadingGeometry { .init() }

    static func reduce(value: inout ChatReadingGeometry, nextValue: () -> ChatReadingGeometry) {
        let next = nextValue()
        value.frames.merge(next.frames) { _, last in last }
        value.textFrames.merge(next.textFrames) { _, last in last }
        if !next.viewport.isEmpty { value.viewport = next.viewport }
        if let bottom = next.tailBottom { value.tailBottom = bottom }
    }
}

private struct ChatReadingRowIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct ChatReadingTextSourceKey: EnvironmentKey {
    static let defaultValue: ChatReadingText.Source? = nil
}

extension EnvironmentValues {
    var chatReadingRowID: String? {
        get { self[ChatReadingRowIDKey.self] }
        set { self[ChatReadingRowIDKey.self] = newValue }
    }

    var chatReadingTextSource: ChatReadingText.Source? {
        get { self[ChatReadingTextSourceKey.self] }
        set { self[ChatReadingTextSourceKey.self] = newValue }
    }
}

extension View {
    func chatReadingMarker(rowID: String?, _ location: ChatReadingMarker.Location) -> some View {
        background {
            if let rowID {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChatReadingGeometryKey.self,
                        value: .init(frames: [
                            ChatReadingMarker(rowID: rowID, location: location):
                                geometry.frame(in: .named("conversation.transcript.scroll"))
                        ])
                    )
                }
            }
        }
    }
}

#if canImport(UIKit)
@MainActor
final class ChatReadingViewport {
    weak var view: UIView?
}

private struct ChatReadingViewportKey: EnvironmentKey {
    static let defaultValue: ChatReadingViewport? = nil
}

extension EnvironmentValues {
    var chatReadingViewport: ChatReadingViewport? {
        get { self[ChatReadingViewportKey.self] }
        set { self[ChatReadingViewportKey.self] = newValue }
    }
}

/// Shares the unobscured viewport's origin with TextKit. Conversion through
/// the mounted views stays current while the lazy stack updates preferences.
struct ChatReadingViewportOrigin: UIViewRepresentable {
    let viewport: ChatReadingViewport

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        viewport.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
