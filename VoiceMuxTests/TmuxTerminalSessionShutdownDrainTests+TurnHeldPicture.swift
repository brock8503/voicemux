import UIKit
import XCTest

@testable import VoiceMux

/// A turn on the tall screen lays the pane out at the turned screen's size (its bottom edge,
/// `TerminalTopOverscan.screenBottom`, its width and height) before the turn's animation draws its first frame, and
/// that frame draws the layout upright. A resize's held picture, placed over the window, goes by the window from before
/// the turn until the turn's transition completes.
///
/// In the simulator (outlined probe, run 20261219-182242), the turn's first frame showed the portrait pane's held
/// picture placed over the landscape window: its last 11 rows, blank below.
extension TmuxTerminalSessionShutdownDrainTests {
    func testAResizesHeldPictureKeepsTheWindowFromBeforeATurnUntilTheTurnEnds() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 10, coverRows: 0)
        defer { scene.restore() }
        let container = scene.container
        try await pumpLines(fixture, surface, 1)
        try await scene.wait(for: "a frame drawn at the bottom") { scene.showsLiveFrame }
        scene.layout()
        let window = container.scrollWindowHeight
        var endTurn: (() -> Void)?
        container.heldPicture.window.turnTransition = { ended in
            endTurn = ended
            return true
        }

        // The turn, in the order the app saw it: the turned screen's bottom edge, far higher in the pane; the resize's
        // hold, taking the portrait frame; the pane at the turned size, and a cover from its layout.
        TerminalTopOverscan.screenBottom = container.bounds.height / 3
        surface.beginRedrawSettle(.resize) { surface.currentFrame() }
        XCTAssertTrue(surface.isHoldingRedraw, "no resize hold began")
        container.frame.size.width -= 4 * scene.cellHeight
        container.frame.size.height -= 6 * scene.cellHeight
        scene.layout()
        container.updateCover(
            height: 2 * scene.cellHeight, visibleHeight: container.scrollWindowHeight - 2 * scene.cellHeight,
            hiddenTop: 0, changedAt: CACurrentMediaTime()
        )
        scene.layout()
        XCTAssertNotNil(container.redrawSettlePictureLayer.contents, "the held picture isn't placed as a resize's")
        XCTAssertLessThan(container.scrollWindowHeight, window - scene.cellHeight, "the turned screen moved no window")
        XCTAssertNotNil(endTurn, "the turn's end was never awaited")
        XCTAssertEqual(
            container.redrawSettleImageView.frame.height, window, accuracy: 1.5,
            "the held picture went by the turned screen's window inside the turn"
        )

        // The turn's transition completes: the picture goes by the turned screen's window.
        endTurn?()
        scene.layout()
        XCTAssertEqual(
            container.redrawSettleImageView.frame.height, container.scrollWindowHeight, accuracy: 1.5,
            "the held view kept the old window after the turn ended"
        )
        await fixture.session.shutdown()
    }
}
