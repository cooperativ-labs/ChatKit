import SwiftUI

#if canImport(UIKit)
import UIKit
typealias ChatPlatformFont = UIFont
#else
import AppKit
typealias ChatPlatformFont = NSFont
#endif

/// The font faces a host app can set, by role and weight.
///
/// Faces are PostScript names the host app has already registered. One that
/// is left out, or that the system cannot find, is drawn in the system font.
/// ChatKit keeps the text styles and sizes, so every face follows Dynamic Type.
public struct ChatTypography: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case body
        /// Headings in the agent's Markdown.
        case heading
        /// Code, commands, paths and diffs.
        case monospace
    }

    public enum Weight: Equatable, Sendable {
        case regular
        case medium
        case semibold
        case bold
    }

    /// One role's faces. Strong emphasis asks for `bold`; an app without a
    /// bold face can name its heaviest one there.
    public struct Faces: Equatable, Sendable {
        public var regular: String?
        public var medium: String?
        public var semibold: String?
        public var bold: String?

        public init(regular: String? = nil, medium: String? = nil, semibold: String? = nil, bold: String? = nil) {
            self.regular = regular
            self.medium = medium
            self.semibold = semibold
            self.bold = bold
        }

        func name(_ weight: Weight) -> String? {
            switch weight {
            case .regular: regular
            case .medium: medium
            case .semibold: semibold
            case .bold: bold
            }
        }
    }

    public var body: Faces
    public var heading: Faces
    public var monospace: Faces

    public init(body: Faces = Faces(), heading: Faces = Faces(), monospace: Faces = Faces()) {
        self.body = body
        self.heading = heading
        self.monospace = monospace
    }

    /// System fonts throughout.
    public static let system = ChatTypography()

    func faces(_ role: Role) -> Faces {
        switch role {
        case .body: body
        case .heading: heading
        case .monospace: monospace
        }
    }
}

extension View {
    /// Sets the faces every ChatKit view inside this one uses.
    public func chatTypography(_ typography: ChatTypography) -> some View {
        environment(\.chatTypography, typography)
    }
}

private struct ChatTypographyKey: EnvironmentKey {
    static let defaultValue = ChatTypography.system
}

extension EnvironmentValues {
    var chatTypography: ChatTypography {
        get { self[ChatTypographyKey.self] }
        set { self[ChatTypographyKey.self] = newValue }
    }

    var chatFonts: ChatFonts { ChatFonts(typography: chatTypography, dynamicTypeSize: dynamicTypeSize) }
}

// MARK: - Resolving a font

/// The semantic styles ChatKit draws in.
enum ChatTextStyle: Equatable {
    case title3, headline, body, callout, subheadline, footnote, caption, caption2

    var swiftUI: Font.TextStyle {
        switch self {
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption
        case .caption2: .caption2
        }
    }

    var platform: ChatPlatformFont.TextStyle {
        switch self {
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }

    /// The weight the style has when none is asked for.
    var ownWeight: ChatTypography.Weight { self == .headline ? .semibold : .regular }
}

struct ChatFontSpec: Equatable {
    var style: ChatTextStyle = .body
    /// Nil is the style's own.
    var weight: ChatTypography.Weight?
    var role: ChatTypography.Role = .body
}

/// Turns a style, weight and role into a font, the same way for SwiftUI and
/// for UIKit text.
struct ChatFonts: Equatable {
    var typography: ChatTypography
    var dynamicTypeSize: DynamicTypeSize

    func font(_ spec: ChatFontSpec) -> Font {
        if let custom = customFont(spec) { return Font(custom as CTFont) }
        var font = Font.system(spec.style.swiftUI)
        if spec.role == .monospace { font = font.monospaced() }
        if let weight = spec.weight { font = font.weight(weight.swiftUI) }
        return font
    }

    /// The font for a run of text, with its inline Markdown applied.
    func platformFont(_ spec: ChatFontSpec, intent: InlinePresentationIntent = []) -> ChatPlatformFont {
        var spec = spec
        if intent.contains(.code) {
            spec.role = .monospace
            spec.weight = .regular
        }
        let isStrong = intent.contains(.stronglyEmphasized)
        let isItalic = intent.contains(.emphasized)

        var strongSpec = spec
        if isStrong { strongSpec.weight = .bold }
        if let custom = customFont(strongSpec) { return isItalic ? custom.chatItalic : custom }

        let preferred = preferredFont(spec.style)
        let font: ChatPlatformFont = switch (spec.role, spec.weight ?? .regular) {
        case (.monospace, let weight): .monospacedSystemFont(ofSize: preferred.pointSize, weight: weight.platform)
        case (_, .regular): preferred
        case (_, let weight): .systemFont(ofSize: preferred.pointSize, weight: weight.platform)
        }
        return font.chatAdding(bold: isStrong, italic: isItalic) ?? font
    }

    /// The marker of a list item, whose digits should line up.
    func markerFont(_ style: ChatTextStyle) -> ChatPlatformFont {
        guard let custom = customFont(ChatFontSpec(style: style, weight: .regular)) else {
            return .monospacedDigitSystemFont(ofSize: preferredFont(style).pointSize, weight: .regular)
        }
        return custom.chatMonospacedDigits
    }

    /// Inline Markdown for a `Text`, which knows only the system's own code
    /// and emphasis fonts.
    func inline(_ text: AttributedString, _ spec: ChatFontSpec) -> AttributedString {
        guard typography != .system else { return text }
        var result = text
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            result[run.range].font = Font(platformFont(spec, intent: intent) as CTFont)
            result[run.range].inlinePresentationIntent = intent.intersection(.strikethrough)
        }
        return result
    }

    func customFont(_ spec: ChatFontSpec) -> ChatPlatformFont? {
        guard let name = typography.faces(spec.role).name(spec.weight ?? spec.style.ownWeight) else { return nil }
        return ChatPlatformFont(name: name, size: preferredFont(spec.style).pointSize)
    }

    private func preferredFont(_ style: ChatTextStyle) -> ChatPlatformFont {
        #if canImport(UIKit)
        .preferredFont(
            forTextStyle: style.platform,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        )
        #else
        .preferredFont(forTextStyle: style.platform)
        #endif
    }
}

private extension ChatTypography.Weight {
    var swiftUI: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }

    var platform: ChatPlatformFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}

private extension ChatPlatformFont {
    /// Nil when the family has no such face.
    func chatAdding(bold: Bool, italic: Bool) -> ChatPlatformFont? {
        guard bold || italic else { return self }
        #if canImport(UIKit)
        var traits = fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: pointSize) }
        #else
        var traits = fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return NSFont(descriptor: fontDescriptor.withSymbolicTraits(traits), size: pointSize)
        #endif
    }

    /// The family's italic, or this face slanted: emphasis must stay visible
    /// in a family that ships without one.
    var chatItalic: ChatPlatformFont {
        if let italic = chatAdding(bold: false, italic: true), italic.fontName != fontName { return italic }
        #if canImport(UIKit)
        let slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return UIFont(descriptor: fontDescriptor.withMatrix(slant), size: pointSize)
        #else
        return self
        #endif
    }

    var chatMonospacedDigits: ChatPlatformFont {
        #if canImport(UIKit)
        let digits: [UIFontDescriptor.FeatureKey: Int] = [
            .type: kNumberSpacingType, .selector: kMonospacedNumbersSelector,
        ]
        return UIFont(descriptor: fontDescriptor.addingAttributes([.featureSettings: [digits]]), size: pointSize)
        #else
        return self
        #endif
    }
}

// MARK: - Using a font

extension View {
    func chatFont(
        _ style: ChatTextStyle,
        _ weight: ChatTypography.Weight? = nil,
        role: ChatTypography.Role = .body
    ) -> some View {
        modifier(ChatFontModifier(spec: ChatFontSpec(style: style, weight: weight, role: role)))
    }

    /// For buttons, fields and pickers, which size their own text. Only the
    /// face changes, and only when the host app set one.
    func chatControlFont(_ style: ChatTextStyle) -> some View {
        modifier(ChatControlFontModifier(style: style))
    }
}

private struct ChatFontModifier: ViewModifier {
    let spec: ChatFontSpec
    @Environment(\.chatTypography) private var typography
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize).font(spec))
    }
}

private struct ChatControlFontModifier: ViewModifier {
    let style: ChatTextStyle
    @Environment(\.chatTypography) private var typography
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        let custom = ChatFonts(typography: typography, dynamicTypeSize: dynamicTypeSize)
            .customFont(ChatFontSpec(style: style))
        content.transformEnvironment(\.font) { font in
            if let custom { font = Font(custom as CTFont) }
        }
    }
}
