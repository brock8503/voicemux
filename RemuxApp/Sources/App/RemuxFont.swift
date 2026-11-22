import SwiftUI
import UIKit

/// The monospaced face (JetBrains Mono) behind Remux's own UI text.
///
/// Sizes start from the system's default point size for each text style and
/// scale with Dynamic Type, so the font behaves like the system fonts it replaces.
enum RemuxFont {
    /// PostScript names of every bundled face, as registered through `UIAppFonts`.
    static let faceNames: [String] = [
        "JetBrainsMono-Regular",
        "JetBrainsMono-Medium",
        "JetBrainsMono-SemiBold",
        "JetBrainsMono-Bold",
    ]

    /// SwiftUI font for a text style; scales with Dynamic Type relative to that style.
    static func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        let uiStyle = uiTextStyle(style)
        return Font.custom(faceName(for: weight), size: defaultSize(for: uiStyle), relativeTo: style)
    }

    /// Fixed-size SwiftUI font for layouts that cannot grow with Dynamic Type (badges, key labels).
    static func fixed(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.custom(faceName(for: weight), fixedSize: size)
    }

    /// UIKit font for a text style, scaled to the given traits' content size category
    /// (the current one when `traits` is nil).
    static func uiFont(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        compatibleWith traits: UITraitCollection? = nil
    ) -> UIFont {
        let face = faceName(for: weight)
        guard let base = UIFont(name: face, size: defaultSize(for: style)) else {
            return UIFont.preferredFont(forTextStyle: style)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
    }

    static let largeTitle = font(.largeTitle)
    static let title3 = font(.title3)
    static let headline = font(.headline, weight: .semibold)
    static let subheadline = font(.subheadline)
    static let body = font(.body)
    static let callout = font(.callout)
    static let footnote = font(.footnote)
    static let caption = font(.caption)
    static let caption2 = font(.caption2)

    private static func faceName(for weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: "JetBrainsMono-Bold"
        case .semibold: "JetBrainsMono-SemiBold"
        case .medium: "JetBrainsMono-Medium"
        default: "JetBrainsMono-Regular"
        }
    }

    private static func faceName(for weight: UIFont.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: "JetBrainsMono-Bold"
        case .semibold: "JetBrainsMono-SemiBold"
        case .medium: "JetBrainsMono-Medium"
        default: "JetBrainsMono-Regular"
        }
    }

    /// Point size of the style at the default (Large) content size category.
    private static func defaultSize(for style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(
            forTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
    }

    private static func uiTextStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        @unknown default: .body
        }
    }
}
