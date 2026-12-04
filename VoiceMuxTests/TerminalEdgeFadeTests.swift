@testable import VoiceMux
import XCTest

final class TerminalEdgeFadeTests: XCTestCase {
    /// Over the toolbar, the bar or the compose bar the fade runs from the screen's bottom edge to 20 points
    /// above their top, so no row shows sharp below them, and none runs hard against their top edge.
    func testBottomFadeRunsFromTheScreenEdgeToAboveTheChrome() {
        for chromeTop in [790.0, 700.0, 560.0] {
            let frame = TerminalEdgeFade.bottomFrame(screenBottom: 874, chromeTop: chromeTop, drawerTop: nil)
            XCTAssertEqual(frame.bottom, 0)
            XCTAssertEqual(874 - frame.height, chromeTop - TerminalEdgeFade.bottomMargin, "chrome top \(chromeTop)")
            XCTAssertLessThan(frame.fadeLength, frame.height)
        }
    }

    /// Under the drawer the fade is a band across its top edge, a little above it and below it, at either
    /// detent: the sheet's glass shows the terminal under it as it is.
    func testBottomFadeStraddlesTheDrawersTopEdge() {
        for drawerTop in [415.0, 60.0] {
            let frame = TerminalEdgeFade.bottomFrame(screenBottom: 874, chromeTop: 760, drawerTop: drawerTop)
            XCTAssertEqual(874 - frame.bottom - frame.height, drawerTop - TerminalEdgeFade.drawerFadeAbove)
            XCTAssertEqual(874 - frame.bottom, drawerTop + TerminalEdgeFade.drawerFadeBelow)
            XCTAssertEqual(frame.fadeLength, TerminalEdgeFade.drawerFadeAbove)
        }
    }

    /// A drawer on its way down, below the chrome's top, no longer counts.
    func testADrawerBelowTheChromeLeavesTheChromesFade() {
        let frame = TerminalEdgeFade.bottomFrame(screenBottom: 874, chromeTop: 760, drawerTop: 800)
        XCTAssertEqual(frame, TerminalEdgeFade.bottomFrame(screenBottom: 874, chromeTop: 760, drawerTop: nil))
    }

    /// The bottom fade blurs what it covers, as the bars' glass does, rather than only dimming it.
    func testBottomFadeBlursMoreThanTheTopFade() {
        XCTAssertGreaterThan(TerminalEdgeFade.Style.bottom.materialOpacity, TerminalEdgeFade.Style.top.materialOpacity)
        XCTAssertGreaterThanOrEqual(TerminalEdgeFade.Style.bottom.materialOpacity, 0.8)
    }
}
