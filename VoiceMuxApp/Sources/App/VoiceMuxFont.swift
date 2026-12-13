import SwiftUI
import UIKit

/// The monospaced face (JetBrains Mono) behind VoiceMux's own UI text.
///
/// Sizes start from the system's default point size for each text style, are multiplied by
/// `VoiceMuxFontScale.shared.factor` (so body text matches the font size set in Settings and the
/// other styles keep their proportions), and scale with Dynamic Type.
enum VoiceMuxFont {
    /// PostScript names of every bundled face, as registered through `UIAppFonts`.
    static let faceNames: [String] = [
        "JetBrainsMono-Regular",
        "JetBrainsMono-Medium",
        "JetBrainsMono-SemiBold",
        "JetBrainsMono-Bold",
    ]

    /// SwiftUI font for a text style; scales with Dynamic Type relative to that style.
    /// `followsBoldText` false keeps the face as asked when iOS's Bold Text is on (typed input, which matches the
    /// terminal's face).
    static func font(_ style: Font.TextStyle, weight: Font.Weight = .regular, followsBoldText: Bool = true) -> Font {
        let uiStyle = uiTextStyle(style)
        let face = faceName(for: uiWeight(weight), followsBoldText: followsBoldText)
        if let size = terminalMatchedSize(for: uiStyle) {
            return Font.custom(face, fixedSize: size)
        }
        return Font.custom(face, size: defaultSize(for: uiStyle), relativeTo: style)
    }

    /// Fixed-size SwiftUI font for layouts that cannot grow with Dynamic Type (badges, key labels).
    static func fixed(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.custom(faceName(for: uiWeight(weight)), fixedSize: size)
    }

    /// The UIKit font `fixed` draws with, to measure text it draws.
    static func uiFixed(_ size: CGFloat, weight: Font.Weight = .regular) -> UIFont {
        UIFont(name: faceName(for: uiWeight(weight)), size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// UIKit font for a text style, scaled to the given traits' content size category
    /// (the current one when `traits` is nil).
    static func uiFont(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        compatibleWith traits: UITraitCollection? = nil,
        followsBoldText: Bool = true
    ) -> UIFont {
        let face = faceName(for: weight, followsBoldText: followsBoldText)
        if let size = terminalMatchedSize(for: style), let matched = UIFont(name: face, size: size) {
            return matched
        }
        guard let base = UIFont(name: face, size: defaultSize(for: style)) else {
            return UIFont.preferredFont(forTextStyle: style)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
    }

    /// Text the user types or dictates (the composers and the voice screen's heard line): the terminal's
    /// own face at the terminal's size, so input reads exactly as it will in the terminal.
    static var terminalInput: Font { font(.body, followsBoldText: false) }
    static var uiTerminalInput: UIFont { uiFont(.body, followsBoldText: false) }

    static var largeTitle: Font { font(.largeTitle) }
    static var title3: Font { font(.title3) }
    static var headline: Font { font(.headline, weight: .semibold) }
    static var subheadline: Font { font(.subheadline) }
    static var body: Font { font(.body) }
    static var callout: Font { font(.callout) }
    static var footnote: Font { font(.footnote) }
    static var caption: Font { font(.caption) }
    static var caption2: Font { font(.caption2) }

    /// Uses the chosen font's one face for every weight (no synthesized bold), or JetBrains Mono when
    /// nil or the face is not registered (its file is gone).
    @MainActor
    static func setChoice(_ font: TerminalFontChoice?) {
        VoiceMuxFontScale.shared.update(customFace: font.flatMap { $0.isAvailable ? $0.postScriptName : nil })
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .bold, .heavy, .black: .bold
        case .semibold: .semibold
        case .medium: .medium
        default: .regular
        }
    }

    /// The bundled face for `weight`, a face heavier with iOS's Bold Text on (as the system font is: regular draws
    /// semibold), unless `followsBoldText` is false. An imported face draws every weight as it is.
    static func faceName(for weight: UIFont.Weight, followsBoldText: Bool = true) -> String {
        if let custom = VoiceMuxFontScale.shared.customFace { return custom }
        let bold = followsBoldText && VoiceMuxFontScale.shared.boldText
        return switch weight {
        case .bold, .heavy, .black: "JetBrainsMono-Bold"
        case .semibold: bold ? "JetBrainsMono-Bold" : "JetBrainsMono-SemiBold"
        case .medium: bold ? "JetBrainsMono-Bold" : "JetBrainsMono-Medium"
        default: bold ? "JetBrainsMono-SemiBold" : "JetBrainsMono-Regular"
        }
    }

    /// The style's size when body text is pinned to the terminal font size, else nil.
    /// The terminal size already reflects Dynamic Type, so these sizes are not scaled again.
    private static func terminalMatchedSize(for style: UIFont.TextStyle) -> CGFloat? {
        guard let body = VoiceMuxFontScale.shared.bodySize else { return nil }
        return defaultSize(for: style) * body / VoiceMuxFontScale.referenceBodySize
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

/// The terminal's effective font size and the chosen face, which VoiceMux's body text matches; other text styles
/// keep their default proportions to body.
///
/// Observable: views that build a `VoiceMuxFont` in `body` re-render when it changes.
/// Written on the main actor only.
@Observable
final class VoiceMuxFontScale: @unchecked Sendable {
    static let shared = VoiceMuxFontScale()

    /// Body point size, or nil to use the system text sizes (the terminal uses Ghostty's default).
    private(set) var bodySize: CGFloat?

    /// PostScript name of the imported face drawing every weight, or nil for JetBrains Mono.
    private(set) var customFace: String?

    /// iOS's Bold Text setting, which draws the bundled faces a weight heavier (`followBoldText`).
    private(set) var boldText = false

    /// Body text at the default content size category, the reference other styles scale from.
    static var referenceBodySize: CGFloat {
        UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
    }

    /// Ghostty sizes fonts at 96 dpi against UIKit's 72-point basis, so a terminal
    /// `font-size` of 10 draws glyphs as large as a 13.3 pt UIKit font.
    static let uiPointsPerTerminalPoint: CGFloat = 96.0 / 72.0

    @MainActor
    func update(terminalFontSize: Float32?) {
        let next = terminalFontSize.flatMap { $0 > 0 ? CGFloat($0) * Self.uiPointsPerTerminalPoint : nil }
        if next != bodySize { bodySize = next }
    }

    @MainActor
    func update(customFace: String?) {
        if customFace != self.customFace { self.customFace = customFace }
    }

    @MainActor
    func update(boldText: Bool) {
        if boldText != self.boldText { self.boldText = boldText }
    }

    /// Reads iOS's Bold Text now and again each time it changes, so open screens redraw at the new weight.
    @MainActor
    func followBoldText() {
        update(boldText: UIAccessibility.isBoldTextEnabled)
        NotificationCenter.default.addObserver(
            forName: UIAccessibility.boldTextStatusDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { VoiceMuxFontScale.shared.update(boldText: UIAccessibility.isBoldTextEnabled) }
        }
    }
}

/// A list section's header, the same everywhere: Home's, in VoiceMux's face at subheadline, semibold, in the theme's
/// secondary text (the system's grey reads at 3.3:1 on a light theme's page), and as written: iOS 18 would capitalize
/// it where iOS 26 doesn't.
struct VoiceMuxSectionHeader: View {
    private let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .textCase(nil)
    }
}

extension Section where Parent == VoiceMuxSectionHeader, Footer == EmptyView, Content: View {
    /// A section titled with `VoiceMuxSectionHeader`; `Section("Title")` would draw its header in the system font.
    init(voiceMuxHeader title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { VoiceMuxSectionHeader(title) })
    }
}
