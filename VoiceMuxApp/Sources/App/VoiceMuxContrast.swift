import UIKit

/// Increase Contrast (Settings > Accessibility > Display & Text Size). The theme colours the app's chrome draws in
/// each have a stronger variant that the trait collection picks while the setting is on, so lines, headers, icons
/// and error words stand further from the page. The system's own colours (secondary text, chevrons, glass) follow
/// the setting by themselves; the terminal's theme and text keep their colours.
enum VoiceMuxContrast {
    /// `standard`, or `high` while Increase Contrast is on.
    static func dynamic(standard: UIColor, high: UIColor) -> UIColor {
        UIColor { $0.accessibilityContrast == .high ? high : standard }
    }

    /// The contrast an error or warning colour must reach while Increase Contrast is on: WCAG's enhanced bars,
    /// 4.5:1 for glyphs and edges (3:1 otherwise) and 7:1 for words (4.5:1 otherwise).
    static func highContrastMinimum(for minimum: Double) -> Double {
        minimum < 4.5 ? 4.5 : 7
    }

    #if DEBUG
    /// UI tests turn the setting on for the app alone with `VOICEMUX_UI_TEST_CONTRAST=high`, since a simulator keeps
    /// its own accessibility settings for every later run.
    static func followUITestOverride() {
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_CONTRAST"] == "high" else { return }
        NotificationCenter.default.addObserver(
            forName: UIScene.willConnectNotification, object: nil, queue: .main
        ) { note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated { scene?.traitOverrides.accessibilityContrast = .high }
        }
    }
    #endif
}

extension VoiceMuxAppPaletteStyle {
    /// How much of the theme's text a role draws in: its opacity over the page, or on a dark theme's rows, its share
    /// of the blend with the page. Increase Contrast (`high`) raises each.
    static func textShare(of role: Role, lightTheme: Bool, high: Bool) -> CGFloat {
        switch role {
        case .rowSurface: high ? 0.13 : 0.07
        case .separator: high ? 0.32 : 0.1
        // 65% of a light theme's dark text is too faint on its pale page (3.1:1 in Latte); 90% reads at 4.5:1 on the
        // page and on Home's darker row shade too (5.5 and 5.0:1 in Latte).
        case .sectionHeader: high ? 1 : (lightTheme ? 0.9 : 0.65)
        case .rowIconForeground: high ? 1 : 0.85
        case .rowIconSurface: high ? 0.18 : 0.08
        // About 3.4:1 on a field in Latte and in Mocha: plainly there, and still unlike typed text.
        case .placeholder: high ? 0.8 : (lightTheme ? 0.7 : 0.5)
        case .background, .homeRowSurface: 0
        }
    }
}
