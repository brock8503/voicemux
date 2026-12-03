@testable import VoiceMux
import XCTest

final class TerminalEdgeFadeTests: XCTestCase {
    /// Text under the toolbar runs on to the screen's bottom edge; the fade must reach from that edge up behind
    /// the toolbar, so no row shows sharp below the toolbar and is cut by the edge.
    func testBottomFadeCoversTheStripBelowTheToolbarAndStartsBehindIt() {
        for (safeAreaBottom, toolbarBottomPadding) in [(34.0, 4.0), (34.0, 2.0), (21.0, 2.0), (0.0, 4.0)] {
            let height = TerminalEdgeFade.bottomHeight(
                safeAreaBottom: safeAreaBottom, toolbarBottomPadding: toolbarBottomPadding
            )
            let strip = safeAreaBottom + toolbarBottomPadding
            XCTAssertGreaterThanOrEqual(height, strip + 16, "safe area \(safeAreaBottom), padding \(toolbarBottomPadding)")
        }
    }

    /// The bottom fade blurs what it covers, as the bars' glass does, rather than only dimming it.
    func testBottomFadeBlursMoreThanTheTopFade() {
        XCTAssertGreaterThan(TerminalEdgeFade.Style.bottom.materialOpacity, TerminalEdgeFade.Style.top.materialOpacity)
        XCTAssertGreaterThanOrEqual(TerminalEdgeFade.Style.bottom.materialOpacity, 0.8)
    }
}
