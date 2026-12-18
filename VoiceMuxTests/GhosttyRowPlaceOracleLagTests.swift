@testable import VoiceMux
import XCTest

/// The place oracle (`GhosttyRowPlaceOracle`) on a slow simulator's frames, a tenth of a second or more apart, whose
/// picture shows the finger and the scroll position a frame late: that lag passes, a jump still fails. The frames are
/// the M6's (runs 20261218-121344-flex-srctl-*), with the pane's bottom at row 8.32.
final class GhosttyRowPlaceOracleLagTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// One frame: its time, place, finger in rows down the pane, `moving`, rows above the bottom and repaint.
    private struct Seen {
        var time: Double
        var place: Double
        var finger: Double?
        var moving = true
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

    /// TallScreen t=320387.058: the finger moved 0.55 rows two frames back, then 0.09, and the picture caught up.
    func testAPictureCatchingUpAFingerAFrameLatePasses() {
        let oracle = oracle([
            Seen(time: 0.621, place: 6.32, finger: 22.00, above: 2.00),
            Seen(time: 0.734, place: 6.32, finger: 22.02, above: 2.21),
            Seen(time: 0.842, place: 6.09, finger: 22.61, above: 2.80),
            Seen(time: 0.950, place: 5.55, finger: 23.16, above: 3.36),
            Seen(time: 1.058, place: 4.89, finger: 23.25, above: 3.45),
            Seen(time: 1.173, place: 4.89, finger: 23.25, above: 3.45)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// Short t=320205.245: the finger seen once, the scroll position 1.23 rows on, and the picture a frame behind it.
    func testAPictureFollowingTheScrollPositionAFrameLateAfterALiftPasses() {
        let oracle = oracle([
            Seen(time: 0.042, place: 1.32, above: 7.01),
            Seen(time: 0.100, place: 1.32, above: 7.01),
            Seen(time: 0.149, place: 1.32, above: 7.01),
            Seen(time: 0.197, place: 1.32, finger: 22.82, above: 5.78),
            Seen(time: 0.245, place: 2.55, above: 4.89, repaint: 1),
            Seen(time: 0.304, place: 3.43, above: 4.82, repaint: 1)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// TallScreen t=320395.103: a touch too quick for any frame to see starts a scroll the picture follows.
    func testAScrollStartedByAnUnseenTouchPasses() {
        let oracle = oracle([
            Seen(time: 0.684, place: 3.32, moving: false, above: 5.00),
            Seen(time: 0.785, place: 3.32, moving: false, above: 5.00),
            Seen(time: 0.901, place: 3.32, moving: false, above: 5.00),
            Seen(time: 1.000, place: 3.32, above: 5.00),
            Seen(time: 1.103, place: 1.21, above: 7.11),
            Seen(time: 1.216, place: 1.26, above: 7.08)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// TallScreenWithMainStalled t=320887.393: a frame that barely moved after the lift, then the coast's next step.
    func testACoastAfterALaggedFramePasses() {
        let oracle = oracle([
            Seen(time: 0.822, place: 3.32, moving: false, above: 5.00, repaint: 2),
            Seen(time: 0.970, place: 2.60, finger: 21.82, above: 6.68, repaint: 2),
            Seen(time: 1.131, place: 1.21, above: 7.11),
            Seen(time: 1.265, place: 1.09, above: 7.23),
            Seen(time: 1.393, place: 49.15, above: 9.19),
            Seen(time: 1.554, place: 47.66, above: 10.66)
        ])
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
    }

    /// The keep-place kit's jump: coasting with no finger, a clear moves the scroll position to the end and the
    /// picture with it. The scroll position moving is no excuse there.
    func testACoastThatJumpsToTheEndWithTheScrollPositionStillFails() {
        let oracle = oracle([
            Seen(time: 0.0, place: 3.00, finger: 20.00, above: 5.32),
            Seen(time: 0.1, place: 2.90, above: 5.42),
            Seen(time: 0.2, place: 2.82, above: 5.50),
            Seen(time: 0.3, place: 2.76, above: 5.56),
            Seen(time: 0.4, place: 2.72, above: 5.60),
            Seen(time: 0.5, place: 8.32, above: 0, repaint: 1)
        ])
        XCTAssertEqual(oracle.counts[.step], 1, oracle.report)
    }

    /// Short t=320190.759: one frame at the bottom in a drag on main's kit still fails, lag or not.
    func testOneFrameOfTheBottomInASlowDragStillFails() {
        let oracle = oracle([
            Seen(time: 0.494, place: 46.72, finger: 27.29, above: 11.24),
            Seen(time: 0.560, place: 47.09, finger: 26.91, above: 10.88),
            Seen(time: 0.625, place: 47.43, finger: 26.53, above: 10.50),
            Seen(time: 0.690, place: 47.83, finger: 26.14, above: 10.12),
            Seen(time: 0.759, place: 8.32, finger: 25.77, above: 9.74, repaint: 1),
            Seen(time: 0.831, place: 48.60, finger: 25.38, above: 9.35, repaint: 1)
        ])
        XCTAssertEqual(kinds(oracle), ["step": 2, "drift": 1, "bottom": 1], oracle.report)
    }

    /// A flick let go and settled, a repaint at rest, then the jump the user sees: it counts as a wrong settled frame,
    /// apart from a rest the finger led to.
    func testAJumpWhereAFlickSettledCountsAsSettled() {
        var frames = [Seen(time: 0, place: 20, finger: 10, above: 10)]
        frames += (1...10).map {
            Seen(time: Double($0) / 10, place: 20 - Double($0) * 0.5, above: 10 + Double($0) * 0.5)
        }
        frames += (11...30).map {
            Seen(time: Double($0) / 10, place: 15, moving: false, above: 15, repaint: $0 < 20 ? 0 : 1)
        }
        frames[25].place = 8.32
        let oracle = oracle(frames)
        XCTAssertEqual(kinds(oracle), ["rest": 2, "bottom": 1], oracle.report)
        XCTAssertEqual(oracle.wrongFrames, [.settled: 2], oracle.report)
        XCTAssertEqual(oracle.ticks[.settled], 1, oracle.report)
        XCTAssertGreaterThan(oracle.stateFrames[.settled] ?? 0, 10, oracle.report)
        XCTAssertNil(oracle.stateFrames[.rest], oracle.report)
        XCTAssertTrue(oracle.report.contains("place wrong drag_wrong=0 still_wrong=0 coast_wrong=0 settled_wrong=2"))
    }
}
