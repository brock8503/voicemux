import XCTest

@testable import VoiceMux

/// A scrolled-up active pane's renderer wake after a clear waits on main for its place: its next change, or a viewport
/// tell once the clearing output is fed (`TmuxClearWakeTells`).
final class TmuxClearWakeTellsTests: XCTestCase {
    func testATellEndsTheWaitOnlyOnceTheClearIsFed() {
        var tells = TmuxClearWakeTells()
        tells.wait(1)
        XCTAssertFalse(tells.told(1), "a tell before the feed is undone by it")
        tells.fed(1)
        XCTAssertTrue(tells.told(1))
        XCTAssertFalse(tells.told(1), "the wait ended at the first tell")
        XCTAssertFalse(tells.changed(1), "the wait ended at the first tell")
    }

    func testAChangeEndsTheWaitFedOrNot() {
        var tells = TmuxClearWakeTells()
        tells.wait(1)
        XCTAssertTrue(tells.changed(1))
        tells.wait(1)
        tells.fed(1)
        XCTAssertTrue(tells.changed(1))
        XCTAssertFalse(tells.changed(1))
    }

    func testAFeedOrATellForAPaneNotWaitingDoesNothing() {
        var tells = TmuxClearWakeTells()
        tells.fed(1)
        XCTAssertFalse(tells.told(1))
        tells.wait(1)
        XCTAssertFalse(tells.told(1), "a feed before the wait doesn't count for it")
        tells.fed(2)
        XCTAssertFalse(tells.told(2))
    }

    func testAClearAfterTheFeedWaitsForItsOwnFeed() {
        var tells = TmuxClearWakeTells()
        tells.wait(1)
        tells.fed(1)
        tells.wait(1)
        XCTAssertFalse(tells.told(1), "the second clear's output isn't fed yet")
        tells.fed(1)
        XCTAssertTrue(tells.told(1))
    }

    func testAGonePaneAndAnEndedSessionWaitForNothing() {
        var tells = TmuxClearWakeTells()
        tells.wait(1)
        tells.wait(2)
        tells.wait(3)
        tells.forget(1)
        tells.keep(only: [3])
        XCTAssertFalse(tells.changed(1))
        XCTAssertFalse(tells.changed(2))
        tells.removeAll()
        XCTAssertFalse(tells.changed(3))
    }

    func testAPaneWaitsFromItsClearUntilItsWaitEnds() {
        var tells = TmuxClearWakeTells()
        XCTAssertFalse(tells.waits(1))
        tells.wait(1)
        tells.fed(1)
        XCTAssertTrue(tells.waits(1), "feeding the clear ends no wait")
        XCTAssertTrue(tells.told(1))
        XCTAssertFalse(tells.waits(1))
    }
}
