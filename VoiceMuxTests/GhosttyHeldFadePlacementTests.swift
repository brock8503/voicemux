import CoreGraphics
import XCTest

@testable import VoiceMux

/// Where a full-screen program's held picture sits while it fades out over the reprint (0.12 s): row for row on the
/// reprint's rows. The numbers are an iPhone 17's on the simulated server, turned to landscape and back with the
/// keyboard up (M4 probe runs, 2026-12-17).
final class GhosttyHeldFadePlacementTests: XCTestCase {
    private typealias Container = GhosttyPaneScrollContainerView
    /// 53 pixels at 3x.
    private let cell: CGFloat = 53.0 / 3

    /// Portrait's picture with the keyboard up (31 rows tall, its 18 rows ending 23 rows down) held through a turn
    /// and back, over portrait's window with the keyboard down (35 rows), whose reprint's 18 rows end 26 rows down:
    /// it is as wide as the window but shorter, so it goes by its rows, 3 rows down, not from the window's top.
    func testAPictureAsWideAsTheWindowButShorterIsPlacedByItsRows() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 31 * cell), rows: GhosttyScreenRows(bottom: 23 * cell, count: 18),
            window: CGSize(width: 400, height: 35 * cell), live: GhosttyScreenRows(bottom: 26 * cell, count: 18),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY, 3 * cell, accuracy: 0.01)
    }

    /// A picture the window's own size is no turn's: it shows from the window's top, as it was taken.
    func testAPictureTheWindowsSizeShowsFromTheTop() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 35 * cell), rows: GhosttyScreenRows(bottom: 23 * cell, count: 18),
            window: CGSize(width: 400, height: 35 * cell), live: GhosttyScreenRows(bottom: 26 * cell, count: 18),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY, 0)
    }

    /// Landscape's 6 rows, 8 rows down a frame drawn at the surface's size, end 14 rows down whether their last row
    /// is filled (content to 14 rows) or blank, as vim's command line is (content to 13): held over portrait's
    /// window, they sit on the reprint's first 6 rows. Noted at the window's bottom (23 rows) they went a row high.
    func testAFrameAtTheSurfacesSizeEndsBelowItsTopRowsWhateverItsLastRowHolds() throws {
        for used in [14 * cell, 13 * cell] {
            let bottom = try XCTUnwrap(Container.heldPictureScreenBottom(
                topRows: 8, screenRows: 6, followed: 23 * cell, usedBottom: used,
                cellHeight: cell
            ))
            XCTAssertEqual(bottom, 14 * cell, accuracy: 0.01)
            let placement = Container.alternateHeldPlacement(
                picture: CGSize(width: 744, height: 23 * cell), rows: GhosttyScreenRows(bottom: bottom, count: 6),
                window: CGSize(width: 400, height: 35 * cell), live: GhosttyScreenRows(bottom: 26 * cell, count: 18),
                cellHeight: cell
            )
            XCTAssertEqual(placement.picture.minY, 0, accuracy: 0.01)
        }
    }

    /// A frame not at the surface's size has no top rows of its own to go by: it keeps the noted bottom's rule, so
    /// noted at the window's bottom a filled last row still ends a row low (the case left), and a blank one right.
    func testAFrameAtAnotherSizeGoesByItsNotedBottom() {
        let filled = Container.heldPictureScreenBottom(
            topRows: nil, screenRows: 6, followed: 23 * cell, usedBottom: 14 * cell,
            cellHeight: cell
        )
        XCTAssertEqual(filled ?? 0, 15 * cell, accuracy: 0.01)
        let blank = Container.heldPictureScreenBottom(
            topRows: nil, screenRows: 6, followed: 23 * cell, usedBottom: 13 * cell,
            cellHeight: cell
        )
        XCTAssertEqual(blank ?? 0, 14 * cell, accuracy: 0.01)
    }
}
