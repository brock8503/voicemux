import XCTest
@testable import VoiceMux

/// Home's ask bar keeps the terminal toolbars' side margins.
final class AgentAskBarWidthTests: XCTestCase {
    func testMatchesTheTerminalToolbarMargins() {
        for (width, isLandscape) in [(CGFloat(393), false), (440, false), (932, true)] {
            let screen = isLandscape ? CGSize(width: width, height: 430) : CGSize(width: width, height: 900)
            XCTAssertEqual(
                AgentAskBar.horizontalPadding(width: width, isLandscape: isLandscape),
                GhosttyPhoneChromeLayout(screenSize: screen).surfaceHorizontalPadding,
                "width \(width)"
            )
        }
    }
}
