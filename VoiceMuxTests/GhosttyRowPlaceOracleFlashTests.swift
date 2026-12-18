@testable import VoiceMux
import XCTest

/// A flash under the finger that lasts two frames: the second moved nothing, but its picture is still the flash's,
/// no row for the finger to hold. Run 20261218-154623-flex-bound-both, the short screen at 27.0 s in the video: the
/// top line went 61 to 51 for two of the probe's frames and came back, and the oracle counted 12 drifts of some 9
/// rows from the flash while the video shows the rows under the finger where they were.
final class GhosttyRowPlaceOracleFlashTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// A finger dragging slowly then held still at row 11, the picture following it, with the frames in `flash`
    /// drawn 10 rows off; frames 1/15 s apart, as the probe read them.
    private func drag(flash: Range<Int>) -> Oracle {
        var oracle = Oracle()
        oracle.noteBottom(Oracle.Picture(place: 48, repaint: 0, rowHeight: Self.rowHeight))
        for index in 0..<40 {
            let moved = Double(min(index, 10)) * 0.1
            let place = 5.32 - moved + (flash.contains(index) ? -10 : 0)
            oracle.observe(Oracle.Frame(
                time: Double(index) / 15,
                picture: Oracle.Picture(place: place, repaint: 0, rowHeight: Self.rowHeight),
                fingerY: (10 + moved) * Self.rowHeight, moving: true, aboveBottom: 20 * Self.rowHeight
            ))
        }
        return oracle
    }

    func testAFlashOfTwoFramesUnderTheFingerIsTwoStepsAndNoDrift() {
        let oracle = drag(flash: 4..<6)
        XCTAssertEqual(oracle.counts[.step], 2, oracle.report)
        XCTAssertNil(oracle.counts[.drift], oracle.report)
    }

    /// A picture that jumps and stays is still caught: the jump is a step.
    func testAJumpThatStaysUnderTheFingerIsAStep() {
        let oracle = drag(flash: 4..<40)
        XCTAssertEqual(oracle.counts[.step], 1, oracle.report)
    }
}
