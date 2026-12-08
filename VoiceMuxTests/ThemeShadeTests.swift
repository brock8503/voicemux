import XCTest
@testable import VoiceMux

/// Home's section surface: each theme's terminal background a fixed step darker in OKLab.
final class ThemeShadeTests: XCTestCase {
    func testOKLabRoundTripsSRGB() {
        for hex: UInt32 in [0x000000, 0xFFFFFF, 0x282A36, 0xEFF1F5, 0x1E1E2E, 0xBD93F9, 0x7F7F7F] {
            XCTAssertEqual(OKLab(hex: hex).hex, hex, String(format: "%06x", hex))
        }
    }

    /// For every bundled theme, light ones included, the shade is darker by the step, keeps the background's
    /// hue, and leaves the theme's text readable on it (WCAG AA, 4.5:1).
    func testEveryThemesShadeIsAStepDarkerInItsOwnHueAndKeepsTextReadable() {
        for theme in TerminalTheme.allCases {
            let background = theme.terminalBackgroundHex
            let shade = ThemeShade.darker(background)
            let from = OKLab(hex: background), to = OKLab(hex: shade)

            XCTAssertLessThan(ThemeShade.relativeLuminance(shade), ThemeShade.relativeLuminance(background), "\(theme)")
            XCTAssertEqual(from.l - to.l, ThemeShade.step, accuracy: 0.006, "\(theme) lightness step")
            XCTAssertEqual(to.a, from.a, accuracy: 0.01, "\(theme) hue")
            XCTAssertEqual(to.b, from.b, accuracy: 0.01, "\(theme) hue")
            XCTAssertGreaterThanOrEqual(
                ThemeShade.contrastRatio(theme.terminalForegroundHex, shade), 4.5,
                "\(theme) text on its shade"
            )
        }
    }

    /// Dracula's shade is a darker Dracula tone: still blue-violet, not grey.
    func testDraculasShadeIsADarkerDraculaTone() {
        let shade = ThemeShade.darker(TerminalTheme.dracula.terminalBackgroundHex)
        let (r, g, b) = ((shade >> 16) & 0xFF, (shade >> 8) & 0xFF, shade & 0xFF)
        XCTAssertGreaterThan(b, r)
        XCTAssertGreaterThan(b, g)
        XCTAssertLessThan(shade, TerminalTheme.dracula.terminalBackgroundHex)
    }

    func testContrastRatioMatchesWCAG() {
        XCTAssertEqual(ThemeShade.contrastRatio(0x000000, 0xFFFFFF), 21, accuracy: 0.01)
        XCTAssertEqual(ThemeShade.contrastRatio(0x777777, 0x777777), 1, accuracy: 0.001)
    }

    /// Section headers and secondary text, the foreground at part opacity, still read at 4.5:1 on the page and
    /// on the row shade in every theme, light ones included.
    func testSectionHeadersAreReadableInEveryTheme() {
        for theme in TerminalTheme.allCases {
            let page = theme.terminalBackgroundUIColor
            let header = VoiceMuxAppPalette.sectionHeader.uiColor(for: theme)
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            var (pr, pg, pb, pa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            header.getRed(&r, green: &g, blue: &b, alpha: &a)
            page.getRed(&pr, green: &pg, blue: &pb, alpha: &pa)
            let drawn = UIColor(red: r * a + pr * (1 - a), green: g * a + pg * (1 - a), blue: b * a + pb * (1 - a), alpha: 1)
            XCTAssertGreaterThanOrEqual(AgentCaptionInk.contrastRatio(drawn, page), 4.5, "\(theme)")

            // And as rows' secondary text, on Home's row shade.
            let shade = UIColor(voicemuxHex: ThemeShade.darker(theme.terminalBackgroundHex))
            var (sr, sg, sb, sa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            shade.getRed(&sr, green: &sg, blue: &sb, alpha: &sa)
            let onShade = UIColor(red: r * a + sr * (1 - a), green: g * a + sg * (1 - a), blue: b * a + sb * (1 - a), alpha: 1)
            XCTAssertGreaterThanOrEqual(AgentCaptionInk.contrastRatio(onShade, shade), 4.5, "\(theme) on its row shade")
        }
    }

    /// A field's placeholder is plainly there on the page and on a field's darker fill, at 3:1 or more in every theme,
    /// and still fainter than typed text, the theme's own foreground.
    func testPlaceholdersAreVisibleAndFainterThanTextInEveryTheme() {
        func drawn(_ color: UIColor, on surface: UIColor) -> UIColor {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            var (sr, sg, sb, sa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            surface.getRed(&sr, green: &sg, blue: &sb, alpha: &sa)
            return UIColor(red: r * a + sr * (1 - a), green: g * a + sg * (1 - a), blue: b * a + sb * (1 - a), alpha: 1)
        }
        for theme in TerminalTheme.allCases {
            let placeholder = VoiceMuxAppPalette.placeholder.uiColor(for: theme)
            let text = UIColor(voicemuxHex: theme.terminalForegroundHex)
            for surface in [theme.terminalBackgroundUIColor, UIColor(voicemuxHex: ThemeShade.darker(theme.terminalBackgroundHex))] {
                let ratio = AgentCaptionInk.contrastRatio(drawn(placeholder, on: surface), surface)
                XCTAssertGreaterThanOrEqual(ratio, 3, "\(theme)")
                XCTAssertLessThan(ratio, AgentCaptionInk.contrastRatio(text, surface), "\(theme): as strong as text")
            }
        }
    }
}
