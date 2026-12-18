import XCTest

@testable import VoiceMux

/// The oracle's text checks (`DrawnPlaceOracle+Text`) on readings made by hand: the place by what the rows say,
/// which must catch a jump to other text even where the rows' numbers look right.
final class DrawnPlaceOracleTextTests: XCTestCase {
    private static let fresh = DrawnTextRead(pumpedAtFrame: 1, fedAtFrame: 1, pumpedAtRead: 1)

    /// A recording of samples a sixtieth of a second apart with the finger at `fingers` and the text's top line at
    /// `tops` (nil: no fresh text). The rows' readings follow the finger, as a frame whose offset looks right.
    private func oracle(fingers: [Double], tops: [Double?]) -> DrawnPlaceOracle {
        var oracle = DrawnPlaceOracle()
        for (index, (finger, top)) in zip(fingers, tops).enumerated() {
            var sample = DrawnPlaceSample(
                time: Double(index) / 60, finger: finger, fingerDown: true, held: false, source: .frame,
                reading: .rows(top: 447 - finger, lastLine: 490)
            )
            sample.textTop = top
            oracle.record(sample)
        }
        return oracle
    }

    func testTheTextsTopLineCountsFromTheWindowsEdge() {
        let rows = (440...500).map { "line \($0)" }
        // Rows from 439 on are lines 440 on; the window's edge is a third of the way down row 446.
        let top = DrawnPlaceOracle.textTop(
            rows: rows, offset: 439, firstRow: 446.33, lastRow: 489, read: Self.fresh
        )
        XCTAssertEqual(try XCTUnwrap(top), 447.33, accuracy: 0.001)
    }

    func testTextAfterAFeedIsNotTaken() {
        let stale = DrawnTextRead(pumpedAtFrame: 2, fedAtFrame: 1, pumpedAtRead: 2)
        let rows = (440...500).map { "line \($0)" }
        XCTAssertNil(DrawnPlaceOracle.textTop(rows: rows, offset: 439, firstRow: 446, lastRow: 489, read: stale))
    }

    func testTextThatFollowsTheFingerPasses() {
        let fingers = (0..<40).map { Double($0) * -0.1 }
        let oracle = oracle(fingers: fingers, tops: fingers.map { 447 - $0 })
        XCTAssertEqual(oracle.textContinuityFailures(), [])
    }

    /// The keep-place video's return drag: the finger moves back a tenth of a row and the text jumps from line 447
    /// to line 70, though the rows' numbers stay where the finger put them.
    func testAJumpToOtherTextFailsWhereTheRowsLookRight() {
        let fingers = (0..<40).map { Double($0) * -0.1 }
        var tops: [Double?] = fingers.map { 447 - $0 }
        for index in 20..<40 { tops[index] = 70 - fingers[index] }
        let oracle = oracle(fingers: fingers, tops: tops)
        XCTAssertEqual(oracle.continuityFailures(), [], "the rows' numbers alone pass it")
        let failures = oracle.textContinuityFailures()
        XCTAssertEqual(failures.count, 1, failures.joined(separator: "\n"))
        XCTAssertTrue(failures.first?.contains("sample 20") ?? false, failures.joined(separator: "\n"))
    }

    func testTooLittleFreshTextFails() {
        let fingers = (0..<40).map { Double($0) * -0.1 }
        let tops: [Double?] = fingers.indices.map { $0 < 3 ? 447 - fingers[$0] : nil }
        XCTAssertEqual(oracle(fingers: fingers, tops: tops).textContinuityFailures().count, 1)
    }
}
