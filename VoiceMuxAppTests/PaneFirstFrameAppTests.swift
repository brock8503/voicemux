import UIKit
import XCTest
@testable import VoiceMux

/// A pane's first frame where its size and the frame's differ by a row (was PaneBorderStatusUITests' and
/// TerminalFirstFrameMismatchUITests'): under a `pane-border-status` line tmux's pane is a row shorter than its
/// layout cell, and a renderer can draw a frame a row taller or shorter than the surface it waits for (build 504384).
/// Either way the pane shows its rows and takes typing, not "Terminal did not publish its first frame".
@MainActor
final class PaneFirstFrameAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAPaneUnderATopBorderStatusLineShowsItsFirstFrame() {
        checkFirstFrame(borderStatus: "top")
    }

    func testAPaneOverABottomBorderStatusLineShowsItsFirstFrame() {
        checkFirstFrame(borderStatus: "bottom")
    }

    /// The pane's first frame comes at the size it is waited for at, so after the 15 s the wait allows (and a
    /// margin) no failure shows, and the pane takes input.
    private func checkFirstFrame(borderStatus: String) {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"pane-border-status":""# + borderStatus + #""}"#
        ])
        AppHarness.spin(timeout: 18) { AXDriver.find("terminal.status.failed") != nil }
        let shown = AXDriver.findAll { $0 == "terminal.status.failed" }.compactMap(\.accessibilityLabel)
        XCTAssertNil(AXDriver.find("terminal.status.failed"), "the pane failed to show: \(shown)")
        XCTAssertNotNil(AXDriver.find("terminal.input.ready"), "the pane never took input")
    }

    /// A first frame 48 px taller than the surface it is waited for (`VOICEMUX_UI_TEST_FIRST_FRAME_HEIGHT_SKEW_PX`)
    /// is shown once the pane is slow, logged as `pane.firstFrameMismatch`, and the pane takes input, before and past
    /// the fail deadline (shortened to 6 s), with no repair panel.
    func testAFirstFrameARowOffShowsThePaneAndTakesTyping() throws {
        let start = RedrawAppProbe.mark()
        AppHarness.launch(AppHarness.seededServerEnvironment.merging([
            "VOICEMUX_UI_TEST_INPUT_READY": "1",
            "VOICEMUX_UI_TEST_FIRST_FRAME_HEIGHT_SKEW_PX": "48",
            "VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS": "6000"
        ]) { $1 })
        XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")

        guard AXDriver.waitFor("terminal.input.ready", timeout: 8) != nil else {
            return XCTFail("the pane never took input: \(loggedEvents(since: start))")
        }
        XCTAssertNil(AXDriver.find("terminal.status.failed"), "repair panel")
        let events = loggedEvents(since: start)
        let mismatch = try XCTUnwrap(events.first { $0.name == "pane.firstFrameMismatch" }, "\(events)")
        XCTAssertNotNil(mismatch["expected"], "\(mismatch)")
        XCTAssertFalse(events.contains { $0.name == "pane.presentationFailed" }, "\(events)")

        // Past the fail deadline it still takes input: the pane never failed.
        AppHarness.spin(timeout: 4.5)
        XCTAssertNotNil(AXDriver.find("terminal.input.ready"), "input went away")
        XCTAssertNil(AXDriver.find("terminal.status.failed"), "repair panel")
    }

    /// The log events (`terminal.log.events`' source) since this test's launch.
    private func loggedEvents(since start: Int) -> [RedrawAppProbe.Event] {
        RedrawAppProbe.keptEvents().filter { $0.number > start }
    }
}
