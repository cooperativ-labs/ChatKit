import SwiftUI

/// The colors a host app can set. Everything left out keeps the system's
/// choice, in light and dark. Fills are lighter uses of the same colors, so a
/// host never sets them one by one.
public struct ChatColors: Equatable, Sendable {
    /// The person's own messages, links and the main buttons.
    public var accent: Color
    /// The glyph on a button filled with `accent`.
    public var onAccent: Color
    /// What the conversation sits on; the composer fades into it. Nil is the
    /// system's background.
    public var background: Color?
    /// Nil keeps the system's label colors.
    public var text: Color?
    public var secondaryText: Color?
    /// Something the agent asked for.
    public var request: Color
    /// Worth a look: a refused send, an agent that needs something.
    public var attention: Color
    /// A send that may or may not have arrived.
    public var uncertain: Color
    public var running: Color
    /// Also an added line in a diff.
    public var success: Color
    /// Also a removed line in a diff.
    public var failure: Color

    public init(
        accent: Color = .accentColor,
        onAccent: Color = .white,
        background: Color? = nil,
        text: Color? = nil,
        secondaryText: Color? = nil,
        request: Color = .yellow,
        attention: Color = .orange,
        uncertain: Color = .indigo,
        running: Color = .blue,
        success: Color = .green,
        failure: Color = .red
    ) {
        self.accent = accent
        self.onAccent = onAccent
        self.background = background
        self.text = text
        self.secondaryText = secondaryText
        self.request = request
        self.attention = attention
        self.uncertain = uncertain
        self.running = running
        self.success = success
        self.failure = failure
    }

    public static let system = ChatColors()
}

extension View {
    /// Colors every ChatKit view inside this one.
    public func chatColors(_ colors: ChatColors) -> some View {
        modifier(ChatColorsModifier(colors: colors))
    }
}

private struct ChatColorsModifier: ViewModifier {
    let colors: ChatColors

    func body(content: Content) -> some View {
        let content = content.environment(\.chatColors, colors).tint(colors.accent)
        if colors.text == nil, colors.secondaryText == nil {
            content
        } else {
            // Sets what `.primary`, `.secondary` and `.tertiary` mean inside.
            let secondary = colors.secondaryText ?? .secondary
            content.foregroundStyle(colors.text ?? .primary, secondary, secondary.opacity(0.6))
        }
    }
}

private struct ChatColorsKey: EnvironmentKey {
    static let defaultValue = ChatColors.system
}

extension EnvironmentValues {
    var chatColors: ChatColors {
        get { self[ChatColorsKey.self] }
        set { self[ChatColorsKey.self] = newValue }
    }
}

extension Color {
    static var chatSeparator: Color {
        #if canImport(UIKit)
        Color(uiColor: .separator)
        #else
        Color(nsColor: .separatorColor)
        #endif
    }

    static var chatSystemBackground: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}
