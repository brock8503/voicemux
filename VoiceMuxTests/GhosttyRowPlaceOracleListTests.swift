@testable import VoiceMux
import XCTest

/// The place oracle's report lists the first violations of each kind: a stuck hold's run of drifts can't hide a jump
/// that came after it. Run 20261218-142939-coord-flex-both5-pair, the tall screen with main stalled: 20 drifts filled
/// the list, and the picture going to the bottom at 94.47 s in the video was counted but not listed.
final class GhosttyRowPlaceOracleListTests: XCTestCase {
    private typealias Oracle = GhosttyRowPlaceOracle
    private static let rowHeight = 14.0

    /// A finger still at row 12 while the picture creeps a tenth of a row a frame for 80 frames (a stuck hold), then
    /// the finger lifts, and at rest the picture jumps 5 rows.
    private func stuckHoldThenARestJump() -> Oracle {
        var oracle = Oracle()
        oracle.noteBottom(Oracle.Picture(place: 48, repaint: 0, rowHeight: Self.rowHeight))
        var places = (0..<80).map { (place: 20 + Double($0) * 0.1, finger: Optional(12.0)) }
        places += (0..<60).map { (place: $0 < 40 ? 28 : 33, finger: nil) }
        for (index, frame) in places.enumerated() {
            oracle.observe(Oracle.Frame(
                time: Double(index) / 60,
                picture: Oracle.Picture(place: frame.place, repaint: 0, rowHeight: Self.rowHeight),
                fingerY: frame.finger.map { $0 * Self.rowHeight }, moving: frame.finger != nil,
                aboveBottom: 20 * Self.rowHeight
            ))
        }
        return oracle
    }

    func testAJumpAfterARunOfDriftsIsListed() {
        let oracle = stuckHoldThenARestJump()
        XCTAssertGreaterThan(oracle.counts[.drift] ?? 0, Oracle.listed, oracle.report)
        XCTAssertTrue(oracle.violations.contains { $0.kind == .rest }, oracle.report)
        XCTAssertEqual(oracle.violations.filter { $0.kind == .drift }.count, Oracle.listed, oracle.report)
    }
}
