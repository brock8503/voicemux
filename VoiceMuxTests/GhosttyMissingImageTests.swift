import GhosttyKit
import XCTest
@testable import VoiceMux

final class GhosttyMissingImageTests: XCTestCase {
    /// The native box's columns are 32-bit: their end is added once they are Int, so a box at the far edge of that
    /// range can't overflow the sum.
    func testANativeBoxBecomesTheViewportsRowsAndColumns() {
        var box = ghostty_terminal_missing_image_s()
        box.image_id = 23
        box.col = 4
        box.row = 2
        box.cols = 10
        box.rows = 3

        XCTAssertEqual(
            GhosttyMissingImage(box, topOverscanRows: 5),
            GhosttyMissingImage(imageID: 23, row: 7, columns: 4..<14, rowCount: 3)
        )

        box.col = .max
        box.cols = 2
        XCTAssertEqual(
            GhosttyMissingImage(box, topOverscanRows: 0).columns,
            Int(UInt32.max)..<Int(UInt32.max) + 2
        )
    }

    /// The phone's log: picture 7 was put back as the pane hydrated short, and Ghostty dropped it while it waited to
    /// recapture the pane at its tall size. The recapture's placeholders are the same, so the next check finds 7
    /// missing still: it is asked for again. 74, which the phone has no copy of, is not.
    func testAPicturePutBackAndMissingAgainIsAskedForAgain() {
        var restores = GhosttyMissingImageRestores()
        XCTAssertEqual(restores.check(missing: [7, 74]).restore, [7, 74])
        restores.restoreFinished(asked: [7, 74], unrestored: [74])

        let check = restores.check(missing: [7, 74, 233])
        XCTAssertEqual(check.restore, [7, 233])
        XCTAssertEqual(check.lost, [7])
        XCTAssertEqual(check.givenUp, [])
    }

    func testAPictureShownOnceItIsPutBackIsDone() {
        var restores = GhosttyMissingImageRestores()
        XCTAssertEqual(restores.check(missing: [7]).restore, [7])
        restores.restoreFinished(asked: [7], unrestored: [])
        XCTAssertEqual(restores.check(missing: []), .init())
        XCTAssertEqual(restores.check(missing: []), .init())
    }

    /// A check before the copy is in (it waits for the pane's own upload) asks for nothing more.
    func testAPictureWaitingToBePutBackIsNotAskedForTwice() {
        var restores = GhosttyMissingImageRestores()
        XCTAssertEqual(restores.check(missing: [7]).restore, [7])
        XCTAssertEqual(restores.check(missing: [7]), .init())
        restores.restoreFinished(asked: [7], unrestored: [])
        XCTAssertEqual(restores.check(missing: [7]).lost, [7])
    }

    /// Each copy put back makes the pane change, and so another check: one lost every time is given up on, once.
    func testAPictureLostEveryTimeIsGivenUpOn() {
        var restores = GhosttyMissingImageRestores()
        var asked = 0
        for _ in 0..<10 {
            let check = restores.check(missing: [7])
            if !check.restore.isEmpty { asked += 1 }
            restores.restoreFinished(asked: check.restore, unrestored: [])
            if !check.givenUp.isEmpty {
                XCTAssertEqual(check.givenUp, [7])
                XCTAssertEqual(check.restore, [])
                break
            }
        }
        XCTAssertEqual(asked, GhosttyMissingImageRestores.attemptLimit)
        XCTAssertEqual(restores.check(missing: [7]), .init())
    }

    /// Shown in between, a picture lost later starts its count again.
    func testAPictureShownInBetweenStartsItsCountAgain() {
        var restores = GhosttyMissingImageRestores()
        for _ in 0..<GhosttyMissingImageRestores.attemptLimit - 1 {
            let check = restores.check(missing: [7])
            restores.restoreFinished(asked: check.restore, unrestored: [])
        }
        XCTAssertEqual(restores.check(missing: []), .init())
        for _ in 0..<GhosttyMissingImageRestores.attemptLimit {
            let check = restores.check(missing: [7])
            XCTAssertEqual(check.restore, [7])
            restores.restoreFinished(asked: check.restore, unrestored: [])
        }
    }

    /// The check runs after each redraw, so a terminal that can't list its missing pictures is logged once, at error,
    /// with the terminal's result code alone.
    func testAFailedListIsLoggedOncePerSurfaceWithItsResult() {
        let sink = TestLogSink()
        var log = GhosttyMissingImagesFailureLog()

        log.record(GHOSTTY_TERMINAL_SURFACE_RESULT_OK, logger: sink.logger)
        XCTAssertTrue(sink.lines("kittyImage.missingImagesFailed").isEmpty)

        log.record(GHOSTTY_TERMINAL_SURFACE_RESULT_FAILED, logger: sink.logger)
        log.record(GHOSTTY_TERMINAL_SURFACE_RESULT_RENDERER_IN_USE, logger: sink.logger)
        let lines = sink.lines("kittyImage.missingImagesFailed")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(sink.contains("error", "terminal", "kittyImage.missingImagesFailed"))
        XCTAssertTrue(
            lines[0].hasSuffix(" kittyImage.missingImagesFailed result=\(GHOSTTY_TERMINAL_SURFACE_RESULT_FAILED.rawValue)"),
            lines[0]
        )
    }
}
