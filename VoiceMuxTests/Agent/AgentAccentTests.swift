import UIKit
import XCTest
@testable import VoiceMux

final class AgentAccentTests: XCTestCase {
    func testAccentIsTheThemesBlueEntry() {
        for theme in TerminalTheme.allCases {
            XCTAssertEqual(
                AgentAccent.uiColor(.fill, theme: theme), theme.paletteUIColor(AgentAccent.paletteIndex),
                "\(theme)"
            )
        }
        XCTAssertEqual(TerminalTheme.dracula.paletteHex(AgentAccent.paletteIndex), 0xCAA9FA)
    }

    func testTextOnTheAccentIsLegibleInEveryTheme() {
        for theme in TerminalTheme.allCases {
            let ratio = AgentCaptionInk.contrastRatio(
                AgentAccent.uiColor(.onFill, theme: theme), AgentAccent.uiColor(.fill, theme: theme)
            )
            XCTAssertGreaterThanOrEqual(ratio, AgentCaptionInk.minimumContrast, "\(theme)")
        }
    }

    func testWithoutAThemeTheAppAccentIsUsed() {
        XCTAssertEqual(AgentAccent.uiColor(.fill, theme: nil), VoiceMuxAccent.uiColor(for: TerminalSettings.default.theme))
        XCTAssertEqual(AgentAccent.uiColor(.onFill, theme: nil), TerminalSettings.default.theme.accentInkUIColor)
    }

    /// Text on the accent reads at 4.5:1 in every theme: white on Latte's blue, dark ink on Dracula's purple.
    @MainActor
    func testTheAccentsInkReadsInEveryTheme() {
        for theme in TerminalTheme.allCases {
            let fill = VoiceMuxAccent.uiColor(for: theme)
            XCTAssertGreaterThanOrEqual(
                AgentCaptionInk.contrastRatio(theme.accentInkUIColor, fill), AgentCaptionInk.minimumContrast, "\(theme)"
            )
            XCTAssertEqual(AgentAccent.uiColor(.onFill, theme: theme), theme.accentInkUIColor, "\(theme)")
        }
        XCTAssertGreaterThan(AgentCaptionInk.relativeLuminance(TerminalTheme.voicemuxLight.accentInkUIColor), 0.8)
        XCTAssertLessThan(AgentCaptionInk.relativeLuminance(TerminalTheme.dracula.accentInkUIColor), 0.1)

        let previous = VoiceMuxAccent.theme
        defer { VoiceMuxAccent.theme = previous }
        VoiceMuxAccent.theme = .dracula
        XCTAssertEqual(VoiceMuxAccent.uiOnFill, TerminalTheme.dracula.accentInkUIColor)
    }
}
