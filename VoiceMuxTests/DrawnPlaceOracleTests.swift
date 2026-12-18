import XCTest

@testable import VoiceMux

/// The scroll replay's oracle (`DrawnPlaceOracle`) judged on recordings made by hand: it must pass a picture that
/// follows the finger and fail each way the phone's picture left it.
final class DrawnPlaceOracleTests: XCTestCase {
    private static func drift(_ index: Int) -> Double {
        98 - Double(index) * 0.1
    }

    /// A recording of a finger moving a tenth of a row a sample from line 98, with `tops` drawn; nil is a sample
    /// that could not be read. The clear is marked at `clearAt`.
    private func oracle(
        tops: [Double?], lastLine: Int = 140, clearAt: Int = 2, step: Double = 0.1
    ) -> DrawnPlaceOracle {
        var oracle = DrawnPlaceOracle()
        for (index, top) in tops.enumerated() {
            var reading = DrawnPlaceSample.Reading.unreadable("no scroll state")
            if let top {
                let last: Int = Int(top) + 43 >= 200 ? 200 : lastLine
                reading = .rows(top: top, lastLine: last)
            }
            oracle.record(DrawnPlaceSample(
                time: Double(index) / 60, finger: Double(index) * step, fingerDown: true, held: false, source: .frame,
                reading: reading
            ))
        }
        oracle.mark("clear", at: Double(clearAt) / 60)
        return oracle
    }

    func testAPictureThatFollowsTheFingerPasses() {
        let oracle = oracle(tops: (0..<40).map { index -> Double? in Self.drift(index) })
        XCTAssertEqual(oracle.origin, 98)
        XCTAssertEqual(oracle.continuityFailures(), [])
        XCTAssertEqual(oracle.bottomFailures(bottomLine: 200), [])
        XCTAssertEqual(oracle.placeFailures(), [])
        XCTAssertEqual(oracle.movementFailures(in: oracle.window(from: "clear")), [])
        XCTAssertEqual(oracle.readabilityFailures(in: oracle.window(from: "clear", seconds: 0.5)), [])
    }

    func testOneFrameOfThePanesBottomFailsContinuityThePlaceAndTheBottom() {
        var tops: [Double?] = (0..<40).map { index -> Double? in Self.drift(index) }
        tops[5] = 157
        let oracle = oracle(tops: tops)
        XCTAssertEqual(oracle.continuityFailures().count, 2, "the step to the bottom and the step back")
        XCTAssertEqual(oracle.bottomFailures(bottomLine: 200).count, 1)
        let place = oracle.placeFailures()
        XCTAssertEqual(place.count, 1)
        XCTAssertTrue(place[0].hasPrefix("sample 5 at 0.08 s (frame, finger down): drawn top line 157.00"), place[0])
        XCTAssertTrue(place[0].contains("expected 97.50 to 98.00"), place[0])
    }

    func testAPictureThatLandsOnOtherRowsFailsThePlaceOnEverySampleAfter() {
        let oracle = oracle(tops: (0..<40).map { index -> Double? in Self.drift(index) - (index >= 10 ? 3.0 : 0.0) })
        XCTAssertEqual(oracle.continuityFailures().count, 1)
        XCTAssertEqual(oracle.placeFailures().count, 30)
        XCTAssertEqual(oracle.movementFailures(in: oracle.window(from: "clear")).count, 1)
    }

    func testAStillFingerAllowsNoMoveAtAll() {
        var tops: [Double?] = Array(repeating: 98, count: 20)
        XCTAssertEqual(oracle(tops: tops, step: 0).continuityFailures(slackRows: 0), [])
        tops[7] = 99
        let moved = oracle(tops: tops, step: 0)
        XCTAssertEqual(moved.continuityFailures(slackRows: 0).count, 2)
        XCTAssertEqual(moved.continuityFailures(slackRows: 1), [])
        XCTAssertEqual(moved.placeFailures(slackRows: 0).count, 1)
    }

    func testAPictureTheFingerNoLongerMovesFails() {
        let oracle = oracle(tops: (0..<40).map { index -> Double? in Self.drift(min(index, 5)) })
        XCTAssertEqual(oracle.continuityFailures(), [], "a stuck picture makes no step")
        XCTAssertEqual(oracle.movementFailures(in: oracle.window(from: "clear")).count, 1)
        XCTAssertFalse(oracle.placeFailures().isEmpty)
    }

    func testUnreadableSamplesAreNeverAPass() {
        let none = oracle(tops: Array(repeating: nil, count: 40))
        XCTAssertEqual(none.readabilityFailures(in: none.window(from: "clear", seconds: 0.5)).count, 1)
        XCTAssertEqual(none.placeFailures().count, 1, "nothing read is no place")
        XCTAssertEqual(none.movementFailures(in: none.window(from: "clear")).count, 1)
        var tops: [Double?] = (0..<40).map { index -> Double? in Self.drift(index) }
        for index in 2..<32 { tops[index] = nil }
        let most = oracle(tops: tops)
        XCTAssertEqual(most.readabilityFailures(in: most.window(from: "clear", seconds: 0.5)).count, 1)
        XCTAssertEqual(most.readabilityFailures(in: most.window(from: "missing")).count, 1, "a mark never made")
        XCTAssertEqual(most.continuityFailures(), [], "the finger's travel over the gap is allowed for")
    }

    /// A frame's place is the scroll state it was drawn at: row k of the screen is `line k + 1`.
    func testAFramesPlaceComesFromItsScrollState() {
        XCTAssertEqual(DrawnPlaceOracle.reading(firstRow: 97, lastRow: 141), .rows(top: 98, lastLine: 141))
        XCTAssertEqual(DrawnPlaceOracle.reading(firstRow: 99.25, lastRow: 127), .rows(top: 100.25, lastLine: 127))
        XCTAssertEqual(DrawnPlaceOracle.reading(firstRow: 157, lastRow: 201), .rows(top: 158, lastLine: 201))
        XCTAssertEqual(
            DrawnPlaceOracle.reading(firstRow: -1, lastRow: 43), .unreadable("the window is off the frame's rows")
        )
    }

    /// The text is read from the live terminal after the frame. Read with no feed between, it is the frame's and
    /// is checked against the row numbers.
    func testFreshTextIsCheckedAgainstTheRowNumbers() {
        let fresh = DrawnTextRead(pumpedAtFrame: 1, fedAtFrame: 1, pumpedAtRead: 1)
        func check(_ rows: [String]?) -> DrawnTextCheck {
            DrawnPlaceOracle.textCheck(rows: rows, offset: 97, firstRow: 97.5, lastRow: 141.5, read: fresh)
        }
        XCTAssertEqual(check((98...142).map { "line \($0)" }), .agrees)
        XCTAssertEqual(check((158...202).map { "line \($0)" }), .disagrees("row 97 reads line 158, not line 98"))
        XCTAssertEqual(check(Array(repeating: "", count: 45)), .blank)
        XCTAssertEqual(check(nil), .unread("the kit read no rows for the frame"))
    }

    /// A read made after a newer feed must not be taken as the frame's: the reprint may have landed, and the rows
    /// at the frame's numbers are then another screen's. Whatever the text says, it is `stale`; so is text for a
    /// frame drawn while a feed was still in flight. Fails if the check ever uses live rows across a feed.
    func testTextReadAfterANewerFeedIsNeverTakenAsTheFrames() {
        let newerFeed = DrawnTextRead(pumpedAtFrame: 0, fedAtFrame: 0, pumpedAtRead: 1)
        let inFlight = DrawnTextRead(pumpedAtFrame: 1, fedAtFrame: 0, pumpedAtRead: 1)
        XCTAssertFalse(newerFeed.isFresh)
        XCTAssertFalse(inFlight.isFresh)
        XCTAssertTrue(DrawnTextRead(pumpedAtFrame: 1, fedAtFrame: 1, pumpedAtRead: 1).isFresh)
        let agreeing = (98...142).map { "line \($0)" }
        let another = (158...202).map { "line \($0)" }
        for read in [newerFeed, inFlight] {
            for rows in [agreeing, another, Array(repeating: "", count: 45)] {
                XCTAssertEqual(
                    DrawnPlaceOracle.textCheck(rows: rows, offset: 97, firstRow: 97, lastRow: 141, read: read), .stale
                )
            }
        }
        // The place never comes from text at all: the same frame reads the same lines whatever the text.
        XCTAssertEqual(DrawnPlaceOracle.reading(firstRow: 97, lastRow: 141), .rows(top: 98, lastLine: 141))
    }

    func testTextThatDisagreesFailsAndStaleTextIsLoggedNotFailed() {
        var oracle = DrawnPlaceOracle()
        for (index, text) in [DrawnTextCheck.agrees, .stale, .disagrees("row 97 reads line 158, not line 98")]
            .enumerated() {
            oracle.record(DrawnPlaceSample(
                time: Double(index), finger: 0, fingerDown: true, held: false, source: .frame,
                reading: .rows(top: 98, lastLine: 141), text: text
            ))
        }
        oracle.note("coast: played by the harness, not UIKit deceleration")
        XCTAssertEqual(oracle.textFailures().count, 1)
        XCTAssertTrue(oracle.textFailures()[0].hasPrefix("sample 2 at 2.00 s"), oracle.textFailures()[0])
        let log = oracle.log.components(separatedBy: "\n")
        XCTAssertEqual(log[0], "coast: played by the harness, not UIKit deceleration")
        XCTAssertTrue(log[1].hasPrefix("text cross-check: 1 DISAGREES, 1 agrees, 1 stale"), log[1])
        XCTAssertTrue(log[3].contains("text stale (a feed stood between the frame and the read)"), log[3])
    }
}
