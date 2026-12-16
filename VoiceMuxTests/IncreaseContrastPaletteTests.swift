import UIKit
import XCTest
@testable import VoiceMux

/// With Increase Contrast on, the theme colours of the app's chrome take their stronger variants: lines, headers
/// and icons draw in more of the theme's text, and error and warning colours reach WCAG's enhanced bars.
final class IncreaseContrastPaletteTests: XCTestCase {
    private let standard = UITraitCollection(accessibilityContrast: .normal)
    private let high = UITraitCollection(accessibilityContrast: .high)

    func testEachRoleDrawsInMoreOfTheThemesTextWithTheSettingOn() {
        let expected = [
            Share(style: VoiceMuxAppPalette.separator, dark: 0.1, light: 0.1, high: 0.32),
            Share(style: VoiceMuxAppPalette.sectionHeader, dark: 0.65, light: 0.9, high: 1),
            Share(style: VoiceMuxAppPalette.rowIconForeground, dark: 0.85, light: 0.85, high: 1),
            Share(style: VoiceMuxAppPalette.rowIconSurface, dark: 0.08, light: 0.08, high: 0.18),
            Share(style: VoiceMuxAppPalette.placeholder, dark: 0.5, light: 0.7, high: 0.8)
        ]
        for theme in [TerminalTheme.dracula, .voicemuxLight] {
            for share in expected {
                let color = share.style.uiColor(for: theme)
                let role = share.style.role
                let without = color.resolvedColor(with: standard).rgba.3
                let with = color.resolvedColor(with: high).rgba.3
                XCTAssertEqual(without, share.standard(in: theme), accuracy: 0.001, "\(role) in \(theme)")
                XCTAssertEqual(with, share.high, accuracy: 0.001, "\(role) in \(theme) with the setting on")
            }
        }
    }

    func testADarkThemesRowsStandFurtherFromThePageWithTheSettingOn() {
        let theme = TerminalTheme.dracula
        let page = AgentCaptionInk.contrastRatio(theme.terminalBackgroundUIColor, .black)
        let row = VoiceMuxAppPalette.rowSurface.uiColor(for: theme)
        let without = AgentCaptionInk.contrastRatio(row.resolvedColor(with: standard), .black)
        let with = AgentCaptionInk.contrastRatio(row.resolvedColor(with: high), .black)
        XCTAssertGreaterThan(without, page)
        XCTAssertGreaterThan(with, without, "the row didn't lighten: \(without) off, \(with) on")
    }

    /// Glyphs and edges read at 4.5:1 and words at 7:1 on the surfaces as they are with the setting on.
    func testEveryBuiltInThemesErrorsReachTheEnhancedBarsWithTheSettingOn() {
        for theme in TerminalTheme.allCases {
            for severity in [ErrorSeverity.error, .warning] {
                let graphic = severity.uiColor(for: theme).resolvedColor(with: high)
                let text = severity.textUIColor(for: theme).resolvedColor(with: high)
                for surface in ErrorSeverity.surfaces(of: theme, high: true) {
                    let foreground = UIColor(voicemuxHex: theme.terminalForegroundHex)
                    // A theme whose own text can't reach the bar falls back to its text, as with the setting off.
                    let best = AgentCaptionInk.contrastRatio(foreground, surface)
                    let graphicRatio = AgentCaptionInk.contrastRatio(graphic, surface)
                    let textRatio = AgentCaptionInk.contrastRatio(text, surface)
                    XCTAssertGreaterThanOrEqual(graphicRatio, min(4.5, best), "\(severity) in \(theme)")
                    XCTAssertGreaterThanOrEqual(textRatio, min(7, best), "\(severity) text in \(theme)")
                }
            }
        }
    }

    /// A role's share of the theme's text on a dark and a light theme, and with the setting on.
    private struct Share {
        let style: VoiceMuxAppPaletteStyle
        let dark: CGFloat
        let light: CGFloat
        let high: CGFloat

        func standard(in theme: TerminalTheme) -> CGFloat { theme.isLight ? light : dark }
    }
}
