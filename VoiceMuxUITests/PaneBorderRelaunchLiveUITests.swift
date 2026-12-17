import XCTest

/// Opt-in live test: after a relaunch, the app attaches to tmux windows that already have `pane-border-status` on,
/// and every pane it shows takes keys: at the attach, after two zoomed pane switches, and after a switch to another
/// window. On TestFlight build 504384 a pane's surface was sized from tmux's rows (one less than its layout cell with
/// the border on), its first frame never matched, and input stayed refused (fixed by 2b941eba). See
/// `PaneBorderLiveTestCase` for the session and its cleanup.
final class PaneBorderRelaunchLiveUITests: PaneBorderLiveTestCase {
    func testBorderOnTopPanesTakeKeysAfterARelaunch() throws {
        try relaunchIntoBorderWindows(position: "top")
    }

    func testBorderAtBottomPanesTakeKeysAfterARelaunch() throws {
        try relaunchIntoBorderWindows(position: "bottom")
    }

    private func relaunchIntoBorderWindows(position: String) throws {
        continueAfterFailure = true
        try startLiveSession()
        makeBorderWindows(position: position)
        assertPaneTakesKeys(after: "\(position) first attach")

        relaunchAndResume()
        assertPaneTakesKeys(after: "\(position) relaunch attach")
        for pane in ["2: ", "3: "] {
            goToPane(pane)
            assertPaneTakesKeys(after: "\(position) switch to pane \(pane.prefix(1))")
        }
        goToPane("1: ", inWindow: "bw2")
        assertPaneTakesKeys(after: "\(position) switch to window bw2")
    }
}
