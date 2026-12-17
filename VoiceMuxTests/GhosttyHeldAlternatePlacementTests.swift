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

    /// A turn with the keyboard up gives a full-screen program only the rows above the toolbar's keys: landscape's 6,
    /// from the first row under the 88-point band to 194.3, short of the window's followed bottom (265). Placed by
    /// that bottom, portrait's 18 rows (ending at 406.3) showed 4 rows down and the 6-row cut showed only their first
    /// 2 until the hold let go (M4 video, 2026-12-17). The rows end where the cut does.
    func testAKeyboardTurnPlacesThePictureAtTheProgramsRowsNotTheWindowsBottom() {
        let bottom = Container.heldLiveRowsBottom(followed: 15 * cell, alternateFloor: 11 * cell)
        XCTAssertEqual(bottom, 11 * cell, accuracy: 0.01)
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 547.7), rows: GhosttyScreenRows(bottom: 23 * cell, count: 18),
            window: CGSize(width: 744, height: 15 * cell), live: GhosttyScreenRows(bottom: bottom, count: 6),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY, 0, accuracy: 0.01)
    }

    /// Turned back upright before landscape's reprint settled, the pane drawn scaled down, the picture's size noted
    /// the window's bottom, 23 rows down (406.3), for landscape's 6 rows, which end at 14 rows (247.3). Placed by it,
    /// the picture's first row went 9 rows up, over the top bar and the clock, until the hold let go (M4 video,
    /// 2026-12-17). Its rows end at most a row below the rows it uses, about where the reprint's 18 rows start.
    func testAPictureNotedAtTheWindowsBottomEndsARowBelowItsUsedRows() throws {
        let bottom = try XCTUnwrap(
            Container.heldScreenRowsBottom(followed: 23 * cell, usedBottom: 14 * cell, cellHeight: cell)
        )
        XCTAssertEqual(bottom, 15 * cell, accuracy: 0.01)
        let placement = Container.alternateHeldPlacement(
            picture: CGSize(width: 744, height: 23 * cell), rows: GhosttyScreenRows(bottom: bottom, count: 6),
            window: CGSize(width: 400, height: 883.3), live: GhosttyScreenRows(bottom: 26 * cell, count: 18),
            cellHeight: cell
        )
        XCTAssertEqual(placement.picture.minY, -cell, accuracy: 0.01)
    }

    /// A screen whose last row is blank, as real vim's command line is, ends a row below its used rows: noted there,
    /// it keeps the noted bottom, as it does with no used rows to go by.
    func testAScreenEndingInABlankRowKeepsItsNotedBottom() {
        XCTAssertEqual(
            Container.heldScreenRowsBottom(followed: 15 * cell, usedBottom: 14 * cell, cellHeight: cell) ?? 0,
            15 * cell, accuracy: 0.01
        )
        XCTAssertEqual(
            Container.heldScreenRowsBottom(followed: 15 * cell, usedBottom: nil, cellHeight: cell) ?? 0,
            15 * cell, accuracy: 0.01
        )
        XCTAssertNil(Container.heldScreenRowsBottom(followed: nil, usedBottom: 14 * cell, cellHeight: cell))
    }

    /// Rows that reach the window's bottom, or a pane shown whole (no cut), end at the followed bottom.
    func testRowsPastTheFollowedBottomEndThere() {
        XCTAssertEqual(Container.heldLiveRowsBottom(followed: 15 * cell, alternateFloor: nil), 15 * cell)
        XCTAssertEqual(Container.heldLiveRowsBottom(followed: 15 * cell, alternateFloor: 20 * cell), 15 * cell)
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

    /// Portrait's screen ends at the last whole row above its window's followed bottom, 729.3: 41 rows down, at 724.3,
    /// as measured on the simulated server (its content and cursor end there when it draws its last row).
    func testAScreenEndsAtTheLastWholeRowAboveItsWindowsFollowedBottom() throws {
        let bottom = try XCTUnwrap(Container.screenRowsBottom(followed: 729.3, cellHeight: cell))
        XCTAssertEqual(bottom, 41 * cell, accuracy: 0.01)
        XCTAssertNil(Container.screenRowsBottom(followed: nil, cellHeight: cell))
        XCTAssertNil(Container.screenRowsBottom(followed: 729.3, cellHeight: 0))
    }

    /// Real vim's command line is blank once it clears and its cursor is at the top, so its content ends a row above
    /// its screen's last row. Placed by the screen's bottom from the window's followed bottom, its picture shows its
    /// first row where a program drawing every row would, not a row low.
    func testAScreenWithABlankLastRowShowsItsFirstRowWhereAFullOnesWould() throws {
        let full = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 883.3), rows: GhosttyScreenRows(bottom: 41 * cell, count: 33),
            window: CGSize(width: 744, height: 406.3), live: GhosttyScreenRows(bottom: 266.3, count: 10),
            cellHeight: cell
        )
        let screenBottom = try XCTUnwrap(Container.screenRowsBottom(followed: 729.3, cellHeight: cell))
        let blankLast = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 883.3), rows: GhosttyScreenRows(bottom: screenBottom, count: 33),
            window: CGSize(width: 744, height: 406.3), live: GhosttyScreenRows(bottom: 266.3, count: 10),
            cellHeight: cell
        )
        XCTAssertEqual(blankLast.picture.minY, full.picture.minY, accuracy: 0.01)
        // By its content's bottom, a row up, it would sit a row low.
        let byContent = Container.alternateHeldPlacement(
            picture: CGSize(width: 400, height: 883.3), rows: GhosttyScreenRows(bottom: 40 * cell, count: 33),
            window: CGSize(width: 744, height: 406.3), live: GhosttyScreenRows(bottom: 266.3, count: 10),
            cellHeight: cell
        )
        XCTAssertEqual(byContent.picture.minY - full.picture.minY, cell, accuracy: 0.01)
    }

    /// The followed bottom is kept for each of the surface's last few sizes, so a turn's picture, taken once the window
    /// has turned, finds its own window's: the newest for a size, within half a point, and none for a size not seen.
    func testTheFollowedBottomIsKeptForEachRecentSurfaceSize() {
        var held = GhosttyHeldPicture()
        held.remember(followedBottom: 729.3, surfaceSize: CGSize(width: 400, height: 883.3))
        held.remember(followedBottom: 266.3, surfaceSize: CGSize(width: 744, height: 406.3))
        held.remember(followedBottom: 700, surfaceSize: CGSize(width: 400, height: 883.3))
        XCTAssertEqual(held.followedBottom(surfaceSize: CGSize(width: 400.2, height: 883.3)), 700)
        XCTAssertEqual(held.followedBottom(surfaceSize: CGSize(width: 744, height: 406.3)), 266.3)
        XCTAssertNil(held.followedBottom(surfaceSize: CGSize(width: 390, height: 844)))
        for height in 1...4 { held.remember(followedBottom: 1, surfaceSize: CGSize(width: 10, height: height)) }
        XCTAssertEqual(held.followedBottoms.count, 4)
        XCTAssertNil(held.followedBottom(surfaceSize: CGSize(width: 744, height: 406.3)), "the oldest size went")
    }
}
