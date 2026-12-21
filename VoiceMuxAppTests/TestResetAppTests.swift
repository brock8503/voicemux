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

    /// The simulated tmux numbers its connections across the process: without a reset the second launch's attach
    /// is connection 2, and what only a first connection does (`abortAfter`, `dropAfter`, its late lines) never
    /// happens in a later test. A session the first launch made elsewhere isn't listed in the next one either.
    func testTheSimulatedTmuxStartsAgainForEachLaunch() {
        for launch in 1...2 {
            // A drop due long after the test makes the connection one the history numbers (only those that can
            // reconnect are); closing the connection cancels it.
            AppHarness.launchSeededSimulatorTerminal(Self.simulatedTmux(["VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "600"]))
            XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 10), "launch \(launch) didn't attach")
            _ = AppHarness.spin(timeout: 5) { SimulatedTmuxControlTransport.connectionHistory.count > 0 }
            XCTAssertEqual(SimulatedTmuxControlTransport.connectionHistory.count, 1, "launch \(launch)'s attach")
            let sessions = SimulatedSessionChanges.shared.applied(to: ["main"])
            XCTAssertEqual(sessions, ["main"], "launch \(launch)'s sessions")
            SimulatedSessionChanges.shared.make("made-elsewhere")
            AppHarness.tearDown()
        }
    }

    /// A connection keeps its timers after its test ends. Its print, 2 s after the attach, finds the history reset
    /// and leaves the next launch's alone: that launch's reconnect would otherwise skip its scrollback.
    func testAnEndedLaunchsPrintLeavesTheNextLaunchsHistoryAlone() {
        AppHarness.launchSeededSimulatorTerminal(Self.simulatedTmux([
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "600", "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "20"
        ]))
        _ = AppHarness.spin(timeout: 5) { SimulatedTmuxControlTransport.connectionHistory.count == 1 }
        XCTAssertFalse(SimulatedTmuxControlTransport.connectionHistory.printed, "printed before the test ended it")
        AppHarness.tearDown()

        // This launch's panes print nothing of their own, so only the ended one's print could mark the history.
        AppHarness.launchSeededSimulatorTerminal(Self.simulatedTmux(["VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "600"]))
        _ = AppHarness.spin(timeout: 3)
        let history = SimulatedTmuxControlTransport.connectionHistory
        XCTAssertEqual(history.count, 1, "the new launch's attach")
        XCTAssertFalse(history.printed, "the ended launch's print marked the new launch's history")
    }

    /// The simulated tmux server, of one window of one pane, with `settings`: a launch without a window or option
    /// setting gets the fixed replay instead, which numbers no connections.
    private static func simulatedTmux(_ settings: [String: String]) -> [String: String] {
        settings.merging(["VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"main","panes":[0]}]"#]) { $1 }
    }
}
