@testable import VoiceMux
import XCTest

/// The place oracle (`GhosttyRowPlaceOracle`) on frames made by hand: it passes a picture that follows the finger and
/// fails each way the phone's picture left it while a pane repainted under a scroll.
final class GhosttyRowPlaceOracleTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// A frame 1/60 s after the one before: `place` in rows, the finger at `finger` rows down the pane or lifted.
    private struct Step {
        var place: Double
        var finger: Double?
        var moving = true
        var repaint = 0
        var above = 20.0
    }

    /// An oracle that saw the pane's bottom at row 48, then `steps`.
    private func oracle(_ steps: [Step]) -> Oracle {
        var oracle = Oracle()
        oracle.noteBottom(Oracle.Picture(place: 48, repaint: 0, rowHeight: Self.rowHeight))
        for (index, step) in steps.enumerated() {
            let place = (step.place.truncatingRemainder(dividingBy: 50) + 50).truncatingRemainder(dividingBy: 50)
            oracle.observe(Oracle.Frame(
                time: Double(index) / 60,
                picture: Oracle.Picture(place: place, repaint: step.repaint, rowHeight: Self.rowHeight),
                fingerY: step.finger.map { $0 * Self.rowHeight }, moving: step.moving,
                aboveBottom: step.above * Self.rowHeight
            ))
        }
        return oracle
    }

    private func kinds(_ oracle: Oracle) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: Oracle.Kind.allCases.compactMap { kind in
            oracle.counts[kind].map { (kind.rawValue, $0) }
        })
    }

    func testAFramesPlaceIsTheRowAtTheStripsTopFromItsSecondMark() throws {
        // Row 9 cut to 5 pixel rows at the strip's top, then rows 10 to 14, 14 pixel rows each.
        let readings = (0..<75).map { pixel -> GhosttyRowMarkOracle.Reading in
            .code(GhosttyRowMarks.code(row: pixel < 5 ? 9 : 10 + (pixel - 5) / 14, repaint: 2))
        }
        let picture = try XCTUnwrap(Oracle.picture(of: GhosttyRowMarkOracle.bands(readings)))
        XCTAssertEqual(picture.place, 10 - 5.0 / 14, accuracy: 0.001)
        XCTAssertEqual(picture.rowHeight, 14, accuracy: 0.001)
        XCTAssertEqual(picture.repaint, 2)
        XCTAssertNil(Oracle.picture(of: GhosttyRowMarkOracle.bands(Array(readings.prefix(19)))), "two marks")
        XCTAssertEqual(Oracle.wrapped(0.1 - 49.9), 0.2, accuracy: 0.001)
    }

    func testAPictureThatFollowsTheFingerThroughRepaintsPasses() {
        // A slow drag down the pane (a tenth of a row a frame), then the finger still, a repaint every 10 frames.
        let drag = (0..<60).map { Step(place: 30 - Double($0) * 0.1, finger: 10 + Double($0) * 0.1, repaint: $0 / 10) }
        let still = (60..<120).map { Step(place: 24.1, finger: 15.9, repaint: $0 / 10) }
        let oracle = oracle(drag + still)
        XCTAssertEqual(kinds(oracle), [:], oracle.report)
        XCTAssertGreaterThan(oracle.stateFrames[.drag] ?? 0, 50)
        XCTAssertGreaterThan(oracle.stateFrames[.still] ?? 0, 40)
        XCTAssertEqual(oracle.stillTicks, 5, "the repaints under the still finger")
    }

    /// The phone's jump: a finger down and still, and one frame of the pane's bottom at a repaint. Its steps take the
    /// finger's hold again, so they are no drift.
    func testOneFrameOfTheBottomUnderAStillFingerFailsTheStepsAndTheBottom() {
        var steps = (0..<40).map { _ in Step(place: 28, finger: 12) }
        steps[30] = Step(place: 48, finger: 12, repaint: 1)
        let oracle = oracle(steps)
        XCTAssertEqual(kinds(oracle), ["step": 2, "bottom": 1], oracle.report)
        XCTAssertTrue(oracle.report.contains("place! bottom t=0.500 still drew the pane's bottom"), oracle.report)
    }

    func testAPictureTheFingerNoLongerMovesDrifts() {
        let steps = (0..<60).map { Step(place: 30 - Double(min($0, 10)) * 0.1, finger: 10 + Double($0) * 0.1) }
        let oracle = oracle(steps)
        XCTAssertNil(oracle.counts[.step], "a stuck picture makes no step")
        XCTAssertGreaterThan(oracle.counts[.drift] ?? 0, 10, oracle.report)
    }

    func testAPictureThatLandsOnOtherRowsUnderAMovingFingerFails() {
        let steps = (0..<60).map { index in
            Step(place: 30 - Double(index) * 0.1 + (index >= 30 ? 6 : 0), finger: 10 + Double(index) * 0.1)
        }
        let oracle = oracle(steps)
        // The jump is the step; the finger's hold is taken again after it, so the rows it lands on are no drift.
        XCTAssertEqual(oracle.counts[.step], 1, oracle.report)
        XCTAssertNil(oracle.counts[.drift], oracle.report)
    }

    func testAPictureThatMovesAtRestFails() {
        var steps = (0..<60).map { _ in Step(place: 28, finger: nil, moving: false) }
        steps[40].place = 31
        let oracle = oracle(steps)
        XCTAssertEqual(kinds(oracle), ["rest": 2], oracle.report)
    }

    func testATickThatStopsACoastFailsAndACoastThatRunsOnPasses() {
        // A coast at 0.7 rows a frame slowing by 2% a frame; the repaint changes at frame 20.
        func coast(stoppedAt stop: Int?) -> [Step] {
            var place = 40.0
            return (0..<50).map { index in
                if stop.map({ index < $0 }) ?? true { place -= 0.7 * pow(0.98, Double(index)) }
                return Step(place: place, finger: nil, repaint: index < 20 ? 0 : 1)
            }
        }
        XCTAssertEqual(kinds(oracle(coast(stoppedAt: nil))), [:])
        let stopped = oracle(coast(stoppedAt: 20))
        XCTAssertEqual(kinds(stopped), ["coast": 1], stopped.report)
        XCTAssertEqual(kinds(oracle(coast(stoppedAt: 30))), [:], "a stop away from a tick is the user's catch")
    }

    func testAFrameWithTooFewMarksIsCountedUnread() {
        var oracle = Oracle()
        oracle.observe(Oracle.Frame(time: 0, picture: nil, fingerY: nil, moving: true, aboveBottom: nil))
        XCTAssertTrue(oracle.report.hasPrefix("place frames=1 read=0 "), oracle.report)
    }
}
