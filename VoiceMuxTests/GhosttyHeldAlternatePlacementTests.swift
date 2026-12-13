import CoreGraphics
import XCTest

@testable import VoiceMux

/// A full-screen program's held picture through a resize (vim rotated to portrait and back). Its rows end at the
/// followed bottom of a surface taller than they are, with a band above them under the top bar, in the picture as on
/// the live surface; the numbers are an iPhone 17's, measured on real tmux and the simulated server.
final class GhosttyHeldAlternatePlacementTests: XCTestCase {
    private typealias Container = GhosttyPaneScrollContainerView
    /// 53 pixels at 3x.
    private let cell: CGFloat = 53.0 / 3

    /// Landscape's 10 rows, ending at 265 under an 88-point band, held over portrait's window, whose followed bottom
    /// is 729.3: the reprint's 33 rows end at the last whole row above it, 41 rows down (724.3), and the picture's
    /// first row sits where the reprint's will, 33 rows up from there.
    func testALandscapeScreenHeldInPortraitShowsItsFirstRowWhereTheReprintsWillBe() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 744, height: 406.3), rows: GhosttyScreenRows(bottom: 15 * cell, count: 10),
            window: CGSize(width: 400, height: 883.3), live: GhosttyScreenRows(bottom: 729.3, count: 33),
            cellHeight: cell
        )
        XCTAssertEqual(placement.view, CGRect(x: 0, y: 0, width: 400, height: 883.3))
        XCTAssertEqual(placement.picture.minY + 5 * cell, 8 * cell, accuracy: 0.01)
        XCTAssertEqual(placement.picture.size, CGSize(width: 744, height: 406.3))
    }

    /// Portrait's picture, its 33 rows under an 8-row band, held over landscape's window, whose followed bottom is
    /// 266.3: the reprint's 10 rows end 15 rows down, and the picture's band goes above its first row's place.
    func testAPortraitScreenHeldInLandscapePutsItsFirstRowWhereTheReprintsWillBe() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 883.3), rows: GhosttyScreenRows(bottom: 41 * cell, count: 33),
            window: CGSize(width: 744, height: 406.3), live: GhosttyScreenRows(bottom: 266.3, count: 10),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY + 8 * cell, 5 * cell, accuracy: 0.01)
    }

    /// Before tmux's new size reaches the surface its rows are still the picture's: the picture's rows end at the
    /// followed bottom, as they will until the reprint.
    func testRowsNotYetResizedEndAtTheFollowedBottom() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 744, height: 406.3), rows: GhosttyScreenRows(bottom: 15 * cell, count: 10),
            window: CGSize(width: 400, height: 883.3), live: GhosttyScreenRows(bottom: 729.3, count: 10),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY + 15 * cell, 41 * cell, accuracy: 0.01)
    }

    /// No row count or cell height to place by (a surface not sized yet): the picture shows from the window's top.
    func testNoRowsShowsThePictureAtTheWindowsTop() {
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 744, height: 406.3), rows: GhosttyScreenRows(bottom: nil, count: 0),
            window: CGSize(width: 400, height: 883.3), live: GhosttyScreenRows(bottom: 724.3, count: 0),
            cellHeight: 0
        )
        XCTAssertEqual(placement.picture.minY, 0)
    }

    /// A program's entry at the pane's own width (train74): its first frame, at the tall grid's rows with the shell's
    /// cursor far below, shows from the top, not by that cursor.
    func testAnEntrysPictureAsWideAsTheWindowShowsFromTheTop() {
        let placement = GhosttyPaneScrollContainerView.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 1766.7), rows: GhosttyScreenRows(bottom: 1607.3, count: 33),
            window: CGSize(width: 400, height: 883.3), live: GhosttyScreenRows(bottom: 729.3, count: 33),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY, 0, accuracy: 0.01)
    }
}
