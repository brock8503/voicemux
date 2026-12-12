import XCTest
@testable import VoiceMux

/// The scroll probe's picture is the part of the pane the screen shows (`pictureHeight`): with the tall screen the
/// pane runs on below the screen's bottom edge, and rows there aren't on the picture. Counted as on it, the rows a
/// pin lifts out of Ghostty's viewport, all of them below the edge, read as the picture losing its foot row.
final class GhosttyPanePictureHeightTests: XCTestCase {
    func testATallPanesPictureEndsAtTheScreensBottomEdge() {
        XCTAssertEqual(GhosttyPaneScrollContainerView.pictureHeight(pane: 1767, cover: 0, window: 874), 874)
    }

    func testThePictureEndsAtTheCoverWhenTheCoverIsHigher() {
        XCTAssertEqual(GhosttyPaneScrollContainerView.pictureHeight(pane: 1767, cover: 1300, window: 874), 467)
        XCTAssertEqual(GhosttyPaneScrollContainerView.pictureHeight(pane: 874, cover: 300, window: 874), 574)
    }

    func testAPaneTheScreenShowsWholeIsAllPicture() {
        XCTAssertEqual(GhosttyPaneScrollContainerView.pictureHeight(pane: 874, cover: 0, window: 874), 874)
    }

    func testACoverOverTheWholePaneLeavesNoPicture() {
        XCTAssertEqual(GhosttyPaneScrollContainerView.pictureHeight(pane: 600, cover: 700, window: 600), 0)
    }
}
