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
}
