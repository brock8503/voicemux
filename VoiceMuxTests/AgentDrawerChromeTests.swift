@testable import VoiceMux
import SwiftUI
import XCTest

/// The drawer's chrome (user pick B, 2026-12-17): no material behind the X and the orb, a small shadow on each,
/// the composer's glass on the sheet, and a light fade at the transcript's top edge.
final class AgentDrawerChromeTests: XCTestCase {
    func testEachControlCastsASmallShadow() {
        XCTAssertEqual(AgentDrawerChrome.controlShadow, .init(radius: 3, yOffset: 1, opacity: 0.35))
    }

    func testTheSheetDrawsTheComposersGlass() {
        XCTAssertEqual(AgentDrawerChrome.sheetBackground, .composerGlass)
    }

    /// Pick B1 (2026-12-17), with the user's rule that the text is gone before the drag area: 20 points, from
    /// nothing at the edge to full.
    func testTheTranscriptFadesOutAtItsTopEdge() {
        XCTAssertEqual(AgentDrawerChrome.topFade, .init(height: 20, edgeOpacity: 0))
    }

    /// The sheet grabber's hit area ends 19.2 points below the sheet's top on iOS 26.4; the transcript, and so the
    /// fade's clear edge, starts at or below it.
    func testTheTranscriptStartsBelowTheDragArea() {
        XCTAssertGreaterThanOrEqual(AgentDrawerChrome.dragAreaDepth, 19.2)
        XCTAssertEqual(AgentDrawerFloatingTopBar<EmptyView, EmptyView>.textTopGap, AgentDrawerChrome.dragAreaDepth)
    }

    func testATopFadeIsClearestAtTheTopEdge() {
        let fade = AgentDrawerChrome.TopFade(height: 20, edgeOpacity: 0.45)
        XCTAssertEqual(fade.stops.first?.opacity, 0.45)
        XCTAssertEqual(fade.stops.last?.opacity, 1)
        XCTAssertEqual(fade.stops.last?.location, 1)
    }
}
