import XCTest
@testable import VoiceMux

/// Where a resize's held picture shows (`GhosttyPaneScrollContainerView.resizedHeldPlacement`), with the numbers the
/// rotation's UI test measured on an iPhone 17 Pro.
final class GhosttyHeldPicturePlacementTests: XCTestCase {
    private typealias Container = GhosttyPaneScrollContainerView

    /// Portrait's tall grid, 1767 points with its last row ending at 1607, held over landscape's 406-point window
    /// whose followed bottom is 246: that row ends there, where the reprint's will, and the rows above it show, not
    /// the grid's history above them.
    func testAPortraitPictureHeldInLandscapeShowsItsLastRowAtTheFollowedBottom() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: 1607, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: 246
        )
        XCTAssertEqual(placement.view, CGRect(x: 0, y: 0, width: 874, height: 406))
        XCTAssertEqual(placement.picture.minY + 1607, 246, accuracy: 0.001)
        XCTAssertEqual(placement.picture.size, CGSize(width: 402, height: 1767))
    }

    /// Landscape's 724-point picture, its last row ending at 583, held over portrait's 883-point window whose
    /// followed bottom is 724: the row ends at 724, and the 141 points above the picture are the view's background,
    /// not the live reprint.
    func testALandscapePictureHeldInPortraitEndsAtTheFollowedBottom() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 874, height: 724), usedBottom: 583, hasHistory: true,
            window: CGSize(width: 402, height: 883), rowsBottom: 724
        )
        XCTAssertEqual(placement.view.height, 883)
        XCTAssertEqual(placement.picture.minY, 141, accuracy: 0.001)
    }

    /// A pane with nothing above its screen keeps its first row at the top: a prompt a few rows down stays there.
    func testAPaneWithNoHistoryKeepsItsTopRow() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 874, height: 724), usedBottom: 60, hasHistory: false,
            window: CGSize(width: 402, height: 883), rowsBottom: 724
        )
        XCTAssertEqual(placement.picture.minY, 0)
    }

    /// A followed bottom past the window's (or below its top) is kept within the window.
    func testTheRowsBottomStaysInTheWindow() {
        let below = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: 1767, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: 1000
        )
        XCTAssertEqual(below.picture.maxY, 406, accuracy: 0.001)
        let above = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: 1767, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: -20
        )
        XCTAssertEqual(above.picture.maxY, 0, accuracy: 0.001)
    }

    /// With no rows read, the picture's own bottom is its rows' bottom.
    func testNoRowsReadUsesThePicturesBottom() {
        let placement = Container.resizedHeldPlacement(
            picture: CGSize(width: 402, height: 1767), usedBottom: nil, hasHistory: true,
            window: CGSize(width: 874, height: 406), rowsBottom: 246
        )
        XCTAssertEqual(placement.picture.maxY, 246, accuracy: 0.001)
    }

    /// Only a picture of another size than the surface's is placed this way: a switch's or a clear's keeps its place.
    func testOnlyAnotherSizeCountsAsResized() {
        let portrait = CGSize(width: 402, height: 1767)
        XCTAssertFalse(Container.isResizedPicture(portrait, viewport: CGSize(width: 402.3, height: 1767)))
        XCTAssertTrue(Container.isResizedPicture(portrait, viewport: CGSize(width: 874, height: 724)))
        XCTAssertTrue(Container.isResizedPicture(portrait, viewport: CGSize(width: 402, height: 1700)))
    }
}
