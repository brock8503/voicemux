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
}
