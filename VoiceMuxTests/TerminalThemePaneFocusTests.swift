import XCTest
@testable import VoiceMux

/// L282: the focused pane's outline. Latte's accent blue read as a bright streak through the glass over the
/// terminal, so Latte outlines it in its quiet grey; the dark themes keep their accent.
final class TerminalThemePaneFocusTests: XCTestCase {
    func testLatteOutlinesTheFocusedPaneInItsQuietGrey() {
        XCTAssertEqual(TerminalTheme.voicemuxLight.paneFocusHex, 0x9CA0B0)
    }

    func testTheDarkThemesOutlineTheFocusedPaneInTheirAccent() {
        for theme in [TerminalTheme.ghosttyDefault, .voicemuxDark, .dracula] {
            XCTAssertEqual(theme.paneFocusHex, theme.accentHex, "\(theme)")
        }
    }

    func testThePaneLinesFocusInkIsTheThemes() {
        let ink = VoiceMuxAccent.paneFocusUIColor(for: .voicemuxLight)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        ink.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertEqual([red, green, blue, alpha].map { Int(($0 * 255).rounded()) }, [0x9C, 0xA0, 0xB0, 255])
    }
}
