import UIKit
import XCTest

@testable import VoiceMux

/// A turn while the user reads the history: the resize's held picture shows the place the user read, its row at the
/// window's top, through the turn and after it. Placed by the followed bottom, it showed the picture's last rows, the
/// live ones from when the hold began, at the top of the turned window with blank below.
///
/// Live (the jump hunt on 6d7b4a201): held at line 167 on the tall screen, the turn's first landscape frames showed
/// lines 211-216, still wrapped at the portrait width, then blank (`redraw.heldMoved` cause=resize dy=-463
/// rows=-26.2).
extension TmuxTerminalSessionShutdownDrainTests {
    func testATurnWhileScrolledUpHoldsThePictureAtThePlacesRows() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 10, coverRows: 0)
        defer { scene.restore() }
        let container = scene.container
        _ = surface.scrollToPosition(row: surface.scrollState.maxRow - 100, cellOffset: 0)
        surface.noteScrollRested()
        scene.layout()
        var endTurn: (() -> Void)?
        container.heldPicture.window.turnTransition = { ended in
            endTurn = ended
            return true
        }

        surface.beginRedrawSettle(.resize) { surface.currentFrame() }
        XCTAssertTrue(surface.isHoldingRedraw, "no resize hold began")
        scene.layout()
        // The picture's top in the pane: the held view's, plus its layer's when a resize's picture is placed there.
        func pictureTop() -> CGFloat {
            let layer = container.redrawSettlePictureLayer
            return container.redrawSettleImageView.frame.minY + (layer.contents == nil ? 0 : layer.frame.minY)
        }
        let held = pictureTop()

        // The turn: the turned screen's bottom edge far higher in the pane, the pane at the turned size.
        TerminalTopOverscan.screenBottom = container.bounds.height / 3
        container.frame.size.width -= 4 * scene.cellHeight
        container.frame.size.height -= 6 * scene.cellHeight
        scene.layout()
        XCTAssertNotNil(container.redrawSettlePictureLayer.contents, "no held picture placed")
        let turning = pictureTop()
        endTurn?()
        scene.layout()
        let turned = pictureTop()

        // The window is the pane's top part before and after the turn, so the place's first row, the picture's top,
        // stays where it was.
        XCTAssertEqual(turning, held, accuracy: scene.cellHeight, "inside the turn the picture moved off the place")
        XCTAssertEqual(turned, held, accuracy: scene.cellHeight, "after the turn the held picture moved off the place")
        await fixture.session.shutdown()
    }
}
