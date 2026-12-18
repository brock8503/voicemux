@testable import VoiceMux
import UIKit
import XCTest

/// The composer wears the drawer's B1 look (user pick, 2026-12-17): the light shadow under its glass, its text fading
/// over its top 20 points from 45%, and a 20 point band of the terminal's background over the rows just above it.
final class ComposerChromeTests: XCTestCase {
    func testTheComposersGlassCastsTheLightShadow() {
        XCTAssertEqual(ComposerChrome.glassShadow, ChromeShadow(radius: 3, yOffset: 1, opacity: 0.35))
    }

    func testTheComposersTextFadesLightlyAtItsTopEdge() {
        XCTAssertEqual(ComposerChrome.textFade, TopEdgeFade(height: 20, edgeOpacity: 0.45))
    }

    func testTheTerminalFadesLightlyWhereItMeetsTheComposer() {
        XCTAssertEqual(ComposerChrome.edgeBand, TopEdgeFade(height: 20, edgeOpacity: 0.45))
    }

    func testAShortDraftsFirstLineShowsInFull() {
        let field = GhosttyComposerUITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
        field.fadeTopEdge(.light)
        XCTAssertNil(field.layer.mask)
    }

    func testTextScrolledUnderTheTopEdgeFadesThere() throws {
        let field = GhosttyComposerUITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
        field.contentSize = CGSize(width: 300, height: 400)
        field.contentOffset = CGPoint(x: 0, y: 40)
        field.fadeTopEdge(.light)
        let mask = try XCTUnwrap(field.layer.mask as? CAGradientLayer)
        let edge = try XCTUnwrap((mask.colors as? [CGColor])?.first)
        XCTAssertEqual(edge.alpha, 0.45, accuracy: 0.001)
        XCTAssertEqual(mask.locations?.last?.doubleValue ?? 0, 20.0 / 120, accuracy: 0.001)
        XCTAssertEqual(mask.frame, field.bounds)
    }

    func testScrollingBackToTheTopClearsTheFade() {
        let field = GhosttyComposerUITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
        field.contentSize = CGSize(width: 300, height: 400)
        field.contentOffset = CGPoint(x: 0, y: 40)
        field.fadeTopEdge(.light)
        field.contentOffset = .zero
        field.fadeTopEdge(.light)
        XCTAssertNil(field.layer.mask)
    }

    /// The band is the terminal's background, so only the terminal's composer lays it; the drawer's sits on glass.
    func testOnlyTheTerminalsComposerSoftensTheEdgeAboveIt() {
        XCTAssertTrue(GhosttyComposeBarOptions.terminal.softensTerminalEdge)
        XCTAssertFalse(GhosttyComposeBarOptions().softensTerminalEdge)
    }
}
