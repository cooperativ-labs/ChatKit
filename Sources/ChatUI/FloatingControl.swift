import SwiftUI

enum FloatingControlMetrics {
    /// The largest text size the controls follow. Past it the title chip
    /// and the composer field would be squeezed to nothing between them.
    static let largestTypeSize = DynamicTypeSize.accessibility1
}

/// The outline a floating control is drawn in.
public enum FloatingControlShape: Sendable {
    /// A glyph-only button: back, gear, "+", send, "⋯".
    case circle
    /// A labelled control: the "+ Session" pill, the title and status chip.
    case capsule

    fileprivate var shape: AnyShape {
        switch self {
        case .circle: AnyShape(Circle())
        case .capsule: AnyShape(Capsule())
        }
    }
}

/// One control that floats over scrolling content, for the host app's own
/// chrome around a conversation: a back button, a status chip, a "⋯". It is
/// drawn in the same glass as the composer.
///
/// On iOS 26 it is Liquid Glass, interactive so it answers a press; before
/// that it is regular material with a hairline edge.
///
/// It grows with Dynamic Type, up to the first accessibility size, so the
/// glyph never outgrows its circle and a row of controls still fits a
/// 375pt screen. It never drops below the 44pt hit target.
public struct FloatingControl<Label: View>: View {
    private let shape: FloatingControlShape
    private let size: CGFloat
    private let tint: Color?
    private let label: Label

    /// - Parameters:
    ///   - size: The resting size at the default text size; never below 44.
    ///   - tint: Fills the control, for the one primary action on a surface.
    public init(
        shape: FloatingControlShape = .circle,
        size: CGFloat = 44,
        tint: Color? = nil,
        @ViewBuilder label: () -> Label
    ) {
        self.shape = shape
        self.size = size
        self.tint = tint
        self.label = label()
    }

    public var body: some View {
        // The cap is applied outside the surface so its scaled size reads
        // the capped text size too.
        FloatingControlSurface(shape: shape, size: max(size, 44), tint: tint, label: label)
            .dynamicTypeSize(...FloatingControlMetrics.largestTypeSize)
    }
}

extension FloatingControl where Label == FloatingControlGlyph {
    /// A circular control showing one SF Symbol.
    public init(systemImage: String, size: CGFloat = 44, tint: Color? = nil) {
        self.init(shape: .circle, size: size, tint: tint) {
            FloatingControlGlyph(systemImage: systemImage)
        }
    }
}

/// A floating control's symbol, sized by text style so it scales with the
/// circle around it.
public struct FloatingControlGlyph: View {
    let systemImage: String

    public var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .imageScale(.large)
    }
}

private struct FloatingControlSurface<Label: View>: View {
    let shape: FloatingControlShape
    let size: CGFloat
    let tint: Color?
    let label: Label

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var side: CGFloat { (size * scale).rounded() }

    var body: some View {
        switch shape {
        case .circle:
            label
                .frame(width: side, height: side)
                .floatingControlBackground(.circle, tint: tint)
        case .capsule:
            label
                .padding(.horizontal, 16)
                .frame(minWidth: side, minHeight: side)
                .floatingControlBackground(.capsule, tint: tint)
        }
    }
}

private extension View {
    /// Glass on iOS 26, material with a hairline edge before it. A tint fills
    /// the control instead, as for the primary action.
    func floatingControlBackground(_ shape: FloatingControlShape, tint: Color? = nil) -> some View {
        modifier(FloatingControlBackground(outline: shape.shape, tint: tint))
    }
}

private struct FloatingControlBackground: ViewModifier {
    let outline: AnyShape
    let tint: Color?

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, macOS 26, *) {
                content.glassEffect(glass, in: outline)
            } else {
                content
                    .background {
                        if let tint {
                            outline.fill(tint)
                        } else {
                            outline.fill(.regularMaterial)
                        }
                    }
                    .overlay {
                        outline.stroke(Color.chatSeparator, lineWidth: 0.5)
                    }
            }
        }
        .contentShape(outline)
    }

    @available(iOS 26, macOS 26, *)
    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return glass.interactive()
    }
}
