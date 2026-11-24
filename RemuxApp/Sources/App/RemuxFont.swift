import SwiftUI
import UIKit

/// The monospaced face (JetBrains Mono) behind Remux's own UI text.
///
/// Sizes start from the system's default point size for each text style, are multiplied by
/// `RemuxFontScale.shared.factor` (so body text matches the font size set in Settings and the
/// other styles keep their proportions), and scale with Dynamic Type.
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
        return Font.custom(faceName(for: weight), size: scaledSize(for: uiStyle), relativeTo: style)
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
        guard let base = UIFont(name: face, size: scaledSize(for: style)) else {
            return UIFont.preferredFont(forTextStyle: style)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
    }

    static var largeTitle: Font { font(.largeTitle) }
    static var title3: Font { font(.title3) }
    static var headline: Font { font(.headline, weight: .semibold) }
    static var subheadline: Font { font(.subheadline) }
    static var body: Font { font(.body) }
    static var callout: Font { font(.callout) }
    static var footnote: Font { font(.footnote) }
    static var caption: Font { font(.caption) }
    static var caption2: Font { font(.caption2) }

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

    private static func scaledSize(for style: UIFont.TextStyle) -> CGFloat {
        defaultSize(for: style) * RemuxFontScale.shared.factor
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

/// How much the app's text is scaled so body text matches the terminal font size in Settings.
///
/// Observable: views that build a `RemuxFont` in `body` re-render when the factor changes.
/// Written on the main actor only.
@Observable
final class RemuxFontScale: @unchecked Sendable {
    static let shared = RemuxFontScale()

    private(set) var factor: CGFloat = 1

    /// Body text at the default content size category, the reference the factor scales from.
    static var referenceBodySize: CGFloat {
        UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
    }

    /// The factor for a Settings font size; `nil` (the default) leaves the system sizes alone.
    static func factor(forFontSize fontSize: Float32?) -> CGFloat {
        guard let fontSize, fontSize > 0 else { return 1 }
        return CGFloat(fontSize) / referenceBodySize
    }

    @MainActor
    func update(fontSize: Float32?) {
        let next = Self.factor(forFontSize: fontSize)
        if next != factor { factor = next }
    }
}
