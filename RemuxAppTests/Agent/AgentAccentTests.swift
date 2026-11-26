import UIKit
import XCTest
@testable import Remux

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
        XCTAssertEqual(AgentAccent.uiColor(.fill, theme: nil), RemuxAccent.uiColor(for: .ghosttyDefault))
        XCTAssertEqual(AgentAccent.uiColor(.onFill, theme: nil), UIColor.white)
    }
}
