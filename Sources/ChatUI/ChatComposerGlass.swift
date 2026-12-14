import SwiftUI

// The two-row composer's look: a Liquid Glass shell holding the text field
// above a footer row of subtle circular buttons.

/// The composer's measurements.
enum ChatComposerMetrics {
    /// The shell's continuous rounded-rectangle corner radius.
    static let cornerRadius: CGFloat = 28
    /// The shell's edge stroke.
    static let hairline: CGFloat = 0.5
    /// From the glass edge to the content inside it.
    static let contentInset: CGFloat = 14
    /// From the screen (or column) edge to the shell.
    static let horizontalMargin: CGFloat = 12
    /// Between the field row and the footer row.
    static let rowSpacing: CGFloat = 8
    /// A footer button's visible circle.
    static let footerButtonSize: CGFloat = 36
    /// A footer button's hit target, never smaller than this.
    static let hitTarget: CGFloat = 44
    /// How far a footer button's hit target reaches past its circle on each
    /// side. The footer row pulls itself out by this much so the circles,
    /// not the targets, line up with the content inset.
    static let hitSlop: CGFloat = (hitTarget - footerButtonSize) / 2
    /// The footer buttons' fill: `Color.primary` at this opacity.
    static let subtleFillOpacity: Double = 0.06
    static let subtleFillOpacityDark: Double = 0.10
    /// The field shows one line at rest and grows upward to this many.
    static let fieldLineLimit = 1...8
    /// Fewer at the accessibility sizes, where eight would fill the screen.
    static let largeTextFieldLineLimit = 1...4
}

/// The composer's shell: Liquid Glass on iOS 26, interactive so it answers a
/// press, with a hairline edge. Before iOS 26 it is regular material with the
/// same hairline, as `FloatingControl` falls back.
struct ChatComposerGlassShell: ViewModifier {
    var cornerRadius: CGFloat = ChatComposerMetrics.cornerRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(iOS 26, macOS 26, *) {
                content.glassEffect(.regular.interactive(), in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
        }
        .overlay {
            shape.strokeBorder(Color.chatSeparator, lineWidth: ChatComposerMetrics.hairline)
        }
        .contentShape(shape)
    }
}

extension View {
    /// Draws this view on the composer's glass shell.
    func chatGlassShell(cornerRadius: CGFloat = ChatComposerMetrics.cornerRadius) -> some View {
        modifier(ChatComposerGlassShell(cornerRadius: cornerRadius))
    }
}

/// Groups the composer's glass (the shell and a glass suggestion list above
/// it) so the shapes render and sample together on iOS 26. `spacing` is how
/// close two shapes come before they melt into one; zero keeps them apart.
/// Before iOS 26 it lays its content out unchanged.
struct ChatComposerGlassGroup<Content: View>: View {
    var spacing: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Marks the footer's leading button; the others sit at the trailing edge.
struct ChatFooterLeading: LayoutValueKey {
    static let defaultValue = false
}

/// The footer's buttons on one line, or wrapped onto more when they do not
/// fit, so none shrinks below its hit target. Every button stays the same
/// view either way: a finger holding the mic is not interrupted.
struct ChatComposerFooterRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }
        let height = lines(subviews, width: width).reduce(0) { $0 + height($1, subviews) }
        return CGSize(width: width, height: max(height, ChatComposerMetrics.hitTarget))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            let lineHeight = height(line, subviews)
            var x = bounds.maxX
            for index in line.reversed() where !subviews[index][ChatFooterLeading.self] {
                let size = size(subviews[index], in: bounds.width)
                x -= size.width
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (lineHeight - size.height) / 2), proposal: ProposedViewSize(size)
                )
            }
            for index in line where subviews[index][ChatFooterLeading.self] {
                let size = size(subviews[index], in: bounds.width)
                subviews[index].place(
                    at: CGPoint(x: bounds.minX, y: y + (lineHeight - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
            }
            y += lineHeight
        }
    }

    private func size(_ subview: LayoutSubview, in width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    /// Subview indices by line, in order, as many to a line as fit.
    private func lines(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        var lines: [[Int]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let next = size(subviews[index], in: width).width
            if used + next > width + 0.5, !lines[lines.count - 1].isEmpty {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(index)
            used += next
        }
        return lines
    }

    private func height(_ line: [Int], _ subviews: Subviews) -> CGFloat {
        line.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0
    }
}

/// A footer button: a 36pt circle with a subtle fill inside a 44pt hit
/// target. `prominent` fills it with the accent instead, for the one primary
/// action when it would go through.
///
/// It grows with Dynamic Type up to `FloatingControlMetrics.largestTypeSize`.
/// Works for menus too, with `.menuStyle(.button)`.
struct ChatComposerFooterButtonStyle: ButtonStyle {
    var prominent = false
    /// Holds a word rather than a glyph, so it widens into a capsule.
    var labelled = false

    func makeBody(configuration: Configuration) -> some View {
        ChatComposerFooterCircle(prominent: prominent, isPressed: configuration.isPressed, labelled: labelled) {
            configuration.label
        }
    }
}

/// The circle a footer button draws; see `ChatComposerFooterButtonStyle`.
struct ChatComposerFooterCircle<Label: View>: View {
    var prominent = false
    var isPressed = false
    var labelled = false
    @ViewBuilder var label: Label

    var body: some View {
        ChatComposerFooterCircleSurface(prominent: prominent, isPressed: isPressed, labelled: labelled, label: label)
            .dynamicTypeSize(...FloatingControlMetrics.largestTypeSize)
    }
}

private struct ChatComposerFooterCircleSurface<Label: View>: View {
    let prominent: Bool
    let isPressed: Bool
    let labelled: Bool
    let label: Label

    @Environment(\.chatColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var side: CGFloat { (ChatComposerMetrics.footerButtonSize * scale).rounded() }
    private var target: CGFloat { side + 2 * ChatComposerMetrics.hitSlop }

    var body: some View {
        label
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, labelled ? 12 : 0)
            .frame(minWidth: side, maxWidth: labelled ? nil : side, minHeight: side, maxHeight: side)
            .background(fill, in: Capsule())
            .opacity(isPressed ? 0.6 : 1)
            .frame(minWidth: target, minHeight: target)
            .contentShape(Rectangle())
    }

    private var foreground: AnyShapeStyle {
        if prominent { return AnyShapeStyle(colors.onAccent) }
        guard isEnabled else { return AnyShapeStyle(.secondary) }
        // A worded button that is not the filled one is an alternative action.
        return labelled ? AnyShapeStyle(colors.accent) : AnyShapeStyle(.primary)
    }

    private var fill: Color {
        if prominent { return colors.accent }
        return Color.primary.opacity(colorScheme == .dark
            ? ChatComposerMetrics.subtleFillOpacityDark
            : ChatComposerMetrics.subtleFillOpacity)
    }
}
