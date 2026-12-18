@testable import VoiceMux
import XCTest

/// The place oracle (`GhosttyRowPlaceOracle`) when the scroll position itself goes to the end with nothing scrolling:
/// the picture follows it to the pane's bottom, so the frame matches the position, but the user's place is lost. The
/// frames are run 20261218-131825-flex-ev-short-m4's (a clear at rest), with the pane's bottom at row 8.32.
final class GhosttyRowPlaceOracleEndTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// One frame: its time, place, finger in rows down the pane, `moving`, rows above the bottom and repaint.
    private struct Seen {
        var time: Double
        var place: Double
        var finger: Double?
        var moving = false
        var above: Double
        var repaint = 0
    }

    private func oracle(_ frames: [Seen]) -> Oracle {
        var oracle = Oracle()
        oracle.noteBottom(Oracle.Picture(place: 8.32, repaint: 0, rowHeight: Self.rowHeight))
        for seen in frames {
            oracle.observe(Oracle.Frame(
                time: seen.time,
                picture: Oracle.Picture(place: seen.place, repaint: seen.repaint, rowHeight: Self.rowHeight),
                fingerY: seen.finger.map { $0 * Self.rowHeight }, moving: seen.moving,
                aboveBottom: seen.above * Self.rowHeight
            ))
        }
        return oracle
    }

    private func kinds(_ oracle: Oracle) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: Oracle.Kind.allCases.compactMap { kind in
            oracle.counts[kind].map { (kind.rawValue, $0) }
        })
    }

    /// t=1122357.336: a clear puts the scroll position at the end, the picture goes to the bottom a repaint later and
    /// comes back at the next clear. The going to the end is a bottom; the picture's two moves are rests.
    func testTheScrollPositionGoingToTheEndWithNothingScrollingIsABottom() {
        let oracle = oracle([
            Seen(time: 0.054, place: 3.89, moving: true, above: 4.12),
            Seen(time: 0.172, place: 4.21, moving: true, above: 4.01),
            Seen(time: 0.248, place: 4.32, above: 4.01),
            Seen(time: 0.336, place: 4.32, above: 0.00),
            Seen(time: 0.422, place: 4.32, above: 0.00),
            Seen(time: 0.496, place: 8.32, above: 0.00, repaint: 1),
            Seen(time: 0.571, place: 8.32, above: 0.00, repaint: 1),
            Seen(time: 0.646, place: 8.32, above: 0.00, repaint: 1),
            Seen(time: 0.714, place: 8.32, above: 0.00, repaint: 1),
            Seen(time: 0.830, place: 8.32, above: 4.00, repaint: 1),
            Seen(time: 0.903, place: 4.32, above: 4.01, repaint: 2),
            Seen(time: 0.982, place: 4.32, above: 4.01, repaint: 2)
        ])
        XCTAssertEqual(kinds(oracle), ["rest": 2, "bottom": 1], oracle.report)
        XCTAssertTrue(oracle.report.contains(
            "place! bottom t=0.336 coast the scroll position went to the end from 4.0 rows up with no finger down"
        ), oracle.report)
    }

    /// Run 20261218-135319-flex-both-ev-tall t=1125042.880: a coast slowing 45 rows up stops at the end in one frame,
    /// no clear at that frame, and the next frame draws the bottom.
    func testACoastThatStopsAtTheEndFromRowsUpIsABottom() {
        let oracle = oracle([
            Seen(time: 0.059, place: 12.43, moving: true, above: 45.89, repaint: 1),
            Seen(time: 0.243, place: 12.77, moving: true, above: 45.55, repaint: 1),
            Seen(time: 0.387, place: 13.04, moving: true, above: 45.32, repaint: 2),
            Seen(time: 0.543, place: 13.15, moving: true, above: 45.17, repaint: 2),
            Seen(time: 0.716, place: 13.26, moving: true, above: 45.05, repaint: 2),
            Seen(time: 0.880, place: 13.32, above: 0.00, repaint: 2),
            Seen(time: 1.019, place: 8.32, above: 0.00)
        ])
        XCTAssertEqual(oracle.counts[.bottom], 1, oracle.report)
        XCTAssertTrue(oracle.report.contains(
            "place! bottom t=0.880 coast the scroll position went to the end from 45.0 rows up with no finger down"
        ), oracle.report)
    }

    /// The picture still on the bottom a frame after the position leaves the end is a frame late; a frame later, the
    /// bottom is drawn with the position rows above it.
    func testTheBottomTwoFramesAfterThePositionLeavesTheEndIsABottom() {
        let oracle = oracle([
            Seen(time: 0.0, place: 8.32, above: 0.00),
            Seen(time: 0.1, place: 8.32, above: 4.00),
            Seen(time: 0.2, place: 8.32, above: 4.00)
        ])
        XCTAssertEqual(kinds(oracle), ["bottom": 1], oracle.report)
        XCTAssertTrue(oracle.report.contains("place! bottom t=0.200 "), oracle.report)
    }

    /// A flick the user sends to the end: the position gets there coasting, which is theirs.
    func testAFlickThatCoastsToTheEndPasses() {
        let oracle = oracle([
            Seen(time: 0.0, place: 2.32, finger: 20.00, moving: true, above: 6.00),
            Seen(time: 0.1, place: 4.32, moving: true, above: 4.00),
            Seen(time: 0.2, place: 7.32, moving: true, above: 1.00),
            Seen(time: 0.3, place: 8.32, moving: true, above: 0.00),
            Seen(time: 0.4, place: 8.32, above: 0.00),
            Seen(time: 0.9, place: 8.32, above: 0.00)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// A drag the user pulls to the end in one frame: a finger was down, so it is theirs.
    func testADragToTheEndPasses() {
        let oracle = oracle([
            Seen(time: 0.0, place: 4.32, finger: 20.00, moving: true, above: 4.00),
            Seen(time: 0.1, place: 8.32, finger: 24.00, moving: true, above: 0.00),
            Seen(time: 0.2, place: 8.32, finger: 24.00, moving: true, above: 0.00)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// Within the rows the bottom check leaves alone, the position settling onto the end is no bottom.
    func testAPositionNearTheEndSettlingOntoItPasses() {
        let oracle = oracle([
            Seen(time: 0.0, place: 7.32, above: 1.00),
            Seen(time: 0.5, place: 7.32, above: 1.00),
            Seen(time: 1.0, place: 7.32, above: 0.00)
        ])
        XCTAssertNil(oracle.counts[.bottom], oracle.report)
    }
}
