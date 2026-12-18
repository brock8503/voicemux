@testable import VoiceMux
import SwiftUI
import XCTest

/// Option a for backlog 163 (user, 2026-12-18): with the drawer's keyboard up, scrolled text ran under the stop X
/// and the orb. The transcript now stays clear down to the foot of their row, then fades in over 20 points, and its
/// first row starts below the fade at rest.
final class AgentDrawerFadePastControlsTests: XCTestCase {
    private typealias Bar = AgentDrawerFloatingTopBar<EmptyView, EmptyView>

    func testAFadeWithAClearDepthStaysClearThatFarThenFades() {
        let fade = TopEdgeFade(height: 20, edgeOpacity: 0, clearDepth: 30)
        XCTAssertEqual(fade.totalHeight, 50)
        XCTAssertEqual(fade.stops.map(\.opacity), [0, 0, 1])
        XCTAssertEqual(fade.stops.map(\.location), [0, 0.6, 1])
    }

    func testAFadeWithoutAClearDepthIsUnchanged() {
        XCTAssertEqual(TopEdgeFade.light.totalHeight, 20)
        XCTAssertEqual(TopEdgeFade.light.stops.map(\.location), [0, 1])
    }

    /// The transcript starts `textTopGap` below the sheet's top, so its clear part runs from there to the foot of the
    /// orb's row, where the Stop X sits too, as in the probe the user picked. Lines under the row carry their own
    /// surface, so the clear part doesn't follow them.
    func testTheTranscriptIsClearDownToTheFootOfTheOrbRow() {
        let rowFoot = AgentDrawerView.orbRowTopPadding + AgentOrbButtonMetrics.target.height
        XCTAssertEqual(AgentDrawerChrome.fadeClearDepth, rowFoot - Bar.textTopGap)
    }

    func testAtRestTheFirstRowStartsBelowTheFade() {
        let fadeHeight = AgentDrawerChrome.topFade?.height ?? 0
        XCTAssertEqual(fadeHeight, 20)
        let rowFoot = AgentDrawerView.orbRowTopPadding + AgentOrbButtonMetrics.target.height
        XCTAssertEqual(Bar.contentTopMargin(barHeight: rowFoot), AgentDrawerChrome.fadeClearDepth + fadeHeight)
    }

    /// A taller bar (a banner under the orb) still pushes the first row below itself.
    func testATallerBarStillPushesTheFirstRowBelowIt() {
        XCTAssertEqual(Bar.contentTopMargin(barHeight: 300), 300 - Bar.textTopGap)
    }
}
