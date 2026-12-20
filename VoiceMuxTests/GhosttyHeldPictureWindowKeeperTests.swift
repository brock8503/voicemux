import XCTest

@testable import VoiceMux

/// `GhosttyHeldPictureWindowKeeper`: inside a turn's transition, a window measured with a new screen bottom goes
/// unused, and the one from before the turn keeps, until the transition completes.
final class GhosttyHeldPictureWindowKeeperTests: XCTestCase {
    private let portrait = GhosttyHeldPictureWindow(
        paneSize: CGSize(width: 400, height: 1766), screenBottom: 874, height: 780, followedBottom: 700
    )
    private var landscape: GhosttyHeldPictureWindow {
        GhosttyHeldPictureWindow(
            paneSize: CGSize(width: 744, height: 724), screenBottom: 402, height: 406, followedBottom: 266
        )
    }

    func testATurnKeepsTheWindowFromBeforeItUntilItEnds() {
        var keeper = GhosttyHeldPictureWindowKeeper()
        XCTAssertEqual(keeper.window(for: portrait), portrait)
        XCTAssertTrue(keeper.screenMoved(landscape))
        keeper.turnBegan()
        // The pane at the turned size, laid out before the turn's animation draws its first frame.
        XCTAssertEqual(keeper.window(for: landscape), portrait)
        XCTAssertEqual(keeper.window(for: landscape), portrait)
        keeper.turnEnded()
        XCTAssertFalse(keeper.screenMoved(landscape), "the turn's end left a window to keep")
        XCTAssertEqual(keeper.window(for: landscape), landscape)
        XCTAssertEqual(keeper.window(for: landscape), landscape)
    }

    func testAScreenMoveWithNoTurnIsTakenAtOnce() {
        var keeper = GhosttyHeldPictureWindowKeeper()
        _ = keeper.window(for: portrait)
        var moved = portrait
        moved.screenBottom = 800
        moved.height = 720
        XCTAssertEqual(keeper.window(for: moved), moved)
    }

    func testATurnToATallerWindowIsTakenAtOnce() {
        var keeper = GhosttyHeldPictureWindowKeeper()
        _ = keeper.window(for: landscape)
        XCTAssertFalse(keeper.screenMoved(portrait), "a turn back to the taller window was kept")
        keeper.turnBegan()
        XCTAssertEqual(keeper.window(for: portrait), portrait)
    }

    func testACoverChangeInsideATurnIsTakenAtOnce() {
        var keeper = GhosttyHeldPictureWindowKeeper()
        _ = keeper.window(for: portrait)
        keeper.turnBegan()
        var covered = portrait
        covered.followedBottom = 500
        XCTAssertFalse(keeper.screenMoved(covered))
        XCTAssertEqual(keeper.window(for: covered), covered)
    }

    func testNoScreenBottomYetKeepsNothing() {
        var keeper = GhosttyHeldPictureWindowKeeper()
        var unknown = portrait
        unknown.screenBottom = 0
        _ = keeper.window(for: unknown)
        XCTAssertFalse(keeper.screenMoved(landscape))
        keeper.turnBegan()
        XCTAssertEqual(keeper.window(for: landscape), landscape)
    }
}
