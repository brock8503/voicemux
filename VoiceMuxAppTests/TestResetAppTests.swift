import XCTest
@testable import VoiceMux

/// Each in-app launch sees its own environment in the app's test hooks, not the first launch's.
@MainActor
final class TestResetAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheScrollHooksFollowEachLaunch() {
        AppHarness.launch(["VOICEMUX_UI_TEST_SCROLL_POSITION": "1", "VOICEMUX_UI_TEST_NEW_ROWS": "1"])
        XCTAssertTrue(GhosttyScrollToBottomTracker.describesPosition, "a launch asking for the scroll position")
        XCTAssertTrue(GhosttyScrollToBottomTracker.countsNewRows, "a launch asking for new rows")
        AppHarness.tearDown()

        AppHarness.launch([:])
        XCTAssertFalse(GhosttyScrollToBottomTracker.describesPosition, "the first launch's scroll position stayed")
        XCTAssertFalse(GhosttyScrollToBottomTracker.countsNewRows, "the first launch's new rows stayed")
    }
}
