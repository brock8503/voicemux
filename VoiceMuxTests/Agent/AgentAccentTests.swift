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
        XCTAssertEqual(AgentAccent.uiColor(.onFill, theme: nil), UIColor.white)
    }
}
