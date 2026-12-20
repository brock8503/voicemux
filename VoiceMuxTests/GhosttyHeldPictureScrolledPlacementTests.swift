import XCTest
@testable import VoiceMux

/// A pane scrolled up through a turn: its held picture shows the rows it showed, not the picture's last rows. The
/// live hunt (2026-12-19) held a place at line 167 in portrait; the turn's first landscape frames showed lines 211 to
/// 216, the portrait picture's last rows placed at landscape's followed bottom.
final class GhosttyHeldPictureScrolledPlacementTests: XCTestCase {
    private typealias Container = GhosttyPaneScrollContainerView

    /// Portrait's tall grid picture, the window's top 300 points down it while scrolled up, held over landscape's
    /// 406-point window: those 300 points go above the window, so the place's first row is at its top.
    func testAScrolledUpPortraitPictureHeldInLandscapeShowsTheRowsItShowed() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: 1607, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: 246, scrolledWindowTop: 300
        )
        XCTAssertEqual(placement.picture.minY, -300, accuracy: 0.001)
        XCTAssertEqual(placement.picture.size, CGSize(width: 402, height: 1767))
        XCTAssertEqual(placement.view, CGRect(x: 0, y: 0, width: 874, height: 406))
    }

    /// At the bottom (no window top noted) the picture's last row stays at the followed bottom.
    func testAtTheBottomThePicturesLastRowStaysAtTheFollowedBottom() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: 1607, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: 246, scrolledWindowTop: nil
        )
        XCTAssertEqual(placement.picture.minY + 1607, 246, accuracy: 0.001)
    }

    /// A window top outside the picture is kept within it.
    func testTheWindowTopStaysInThePicture() {
        let picture = CGSize(width: 402, height: 1767)
        let window = CGSize(width: 874, height: 406)
        let above = Container.resizedHeldPlacement(
            picture: picture, usedBottom: 1607, hasHistory: true, window: window, rowsBottom: 246,
            scrolledWindowTop: -40
        )
        XCTAssertEqual(above.picture.minY, 0, accuracy: 0.001)
        let below = Container.resizedHeldPlacement(
            picture: picture, usedBottom: 1607, hasHistory: true, window: window, rowsBottom: 246,
            scrolledWindowTop: 5000
        )
        XCTAssertEqual(below.picture.minY, -1767, accuracy: 0.001)
    }

    /// The window's top is noted for each surface size: the turned size's layout doesn't overwrite the picture's.
    func testTheWindowTopIsKeptForEachSurfaceSize() {
        var held = GhosttyScrolledWindowTops()
        let portrait = CGSize(width: 402, height: 1767)
        let landscape = CGSize(width: 874, height: 724)
        held.remember(300, surfaceSize: portrait)
        held.remember(nil, surfaceSize: landscape)
        XCTAssertEqual(held.top(surfaceSize: CGSize(width: 402.2, height: 1767)), 300)
        XCTAssertNil(held.top(surfaceSize: landscape))
        held.remember(nil, surfaceSize: portrait)
        XCTAssertNil(held.top(surfaceSize: portrait), "back at the bottom")
    }
}
