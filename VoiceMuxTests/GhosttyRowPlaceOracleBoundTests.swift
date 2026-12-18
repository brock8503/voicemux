@testable import VoiceMux
import XCTest

/// The place oracle (`GhosttyRowPlaceOracle`) fails a move the user sees: three rows or more at rest, coasting or
/// under the finger. Less than that is a slow simulator's frame late or a place read from whole pixels. A frame that
/// jumped under the finger is no row for the finger to hold.
final class GhosttyRowPlaceOracleBoundTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// A frame 1/60 s after the one before: `place` in rows, the finger at `finger` rows down the pane or lifted.
    private struct Step {
        var place: Double
        var finger: Double?
        var moving = true
    }

    private func oracle(_ steps: [Step]) -> Oracle {
        var oracle = Oracle()
        oracle.noteBottom(Oracle.Picture(place: 48, repaint: 0, rowHeight: Self.rowHeight))
        for (index, step) in steps.enumerated() {
            oracle.observe(Oracle.Frame(
                time: Double(index) / 60,
                picture: Oracle.Picture(place: step.place, repaint: 0, rowHeight: Self.rowHeight),
                fingerY: step.finger.map { $0 * Self.rowHeight }, moving: step.moving,
                aboveBottom: 20 * Self.rowHeight
            ))
        }
        return oracle
    }

    private func kinds(_ oracle: Oracle) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: Oracle.Kind.allCases.compactMap { kind in
            oracle.counts[kind].map { (kind.rawValue, $0) }
        })
    }

    /// The picture at rest moves `rows` at frame 40 and stays there.
    private func rest(moving rows: Double) -> Oracle {
        oracle((0..<60).map { Step(place: $0 < 40 ? 28 : 28 + rows, finger: nil, moving: false) })
    }

    /// A coast held still (`moving`, no finger) whose picture moves `rows` at frame 20 and stays there.
    private func coast(stepping rows: Double) -> Oracle {
        oracle((0..<30).map { Step(place: $0 < 20 ? 28 : 28 + rows, finger: nil) })
    }

    /// A finger still at row 12 while the picture creeps a twentieth of a row a frame for `frames` frames.
    private func creep(frames: Int) -> Oracle {
        oracle((0..<80).map { Step(place: 28 + Double(min($0, frames)) * 0.05, finger: 12) })
    }

    func testARestMoveUnderThreeRowsPassesAndOneOfThreeFails() {
        XCTAssertEqual(kinds(rest(moving: 2.9)), [:], rest(moving: 2.9).report)
        XCTAssertEqual(kinds(rest(moving: -3)), ["rest": 1], rest(moving: -3).report)
    }

    func testACoastStepUnderThreeRowsPassesAndOneOfThreeFails() {
        XCTAssertEqual(kinds(coast(stepping: 2.9)), [:], coast(stepping: 2.9).report)
        XCTAssertEqual(kinds(coast(stepping: 3)), ["step": 1], coast(stepping: 3).report)
    }

    func testADriftUnderThreeRowsPassesAndOneOfThreeFails() {
        XCTAssertEqual(kinds(creep(frames: 50)), [:], creep(frames: 50).report)
        let far = creep(frames: 70)
        XCTAssertNil(far.counts[.step], far.report)
        XCTAssertGreaterThan(far.counts[.drift] ?? 0, 0, far.report)
    }

    /// Run 20261218-142939-coord-flex-both5-pair, the short screen: a drag's second frame drew rows 24 off and the next
    /// put them back. The two steps fail; the drag that follows the finger after them does not drift.
    func testAFrameThatJumpedUnderTheFingerIsNoRowForItToHold() {
        var steps = (0..<40).map { Step(place: 30 - Double($0) * 0.1, finger: 10 + Double($0) * 0.1) }
        steps[1].place += 24
        let oracle = oracle(steps)
        XCTAssertEqual(kinds(oracle), ["step": 2], oracle.report)
    }
}
