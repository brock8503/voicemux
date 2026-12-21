import UIKit
import XCTest
@testable import VoiceMux

/// A pane's first frame that comes late or never (was ErrorStatesUITests), each held back
/// `VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS` on the seeded session.
@MainActor
final class PaneFirstFrameDeadlineAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A first frame later than 2 s, as on a slow or busy device, isn't a disconnection: the pane shows once it
    /// comes, with no repair panel, and the log says it was slow, once.
    func testAFirstFrameLaterThanTwoSecondsShowsThePaneNotTheDisconnectedPanel() {
        let start = PaneFirstFrameAppLaunch.openSession(["VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS": "4000"])
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 15), "the pane never got ready")
        XCTAssertNil(AXDriver.find("terminal.status.failed"), "the late frame showed the repair panel")
        let events = RedrawAppProbe.events(since: start)
        XCTAssertEqual(events.filter { $0.name == "pane.firstFrameSlow" }.count, 1, "\(events)")
        XCTAssertFalse(events.contains { $0.name == "pane.presentationFailed" }, "\(events)")
    }

    /// A first frame that doesn't come by the fail deadline (shortened to 3 s) is a broken renderer: the repair
    /// panel shows, and the log says it was the first frame's deadline.
    func testAFirstFramePastItsFailDeadlineShowsTheDisconnectedPanel() throws {
        let start = PaneFirstFrameAppLaunch.openSession([
            "VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS": "6000", "VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS": "3000"
        ])
        XCTAssertNotNil(AXDriver.waitFor("terminal.status.failed", timeout: 10), "no repair panel")
        // The panel's words, static texts as the UI test's staticTexts read them; its button shares the identifier.
        let shown = AXDriver.findAll { $0 == "terminal.status.failed" }
            .filter { $0.accessibilityTraits.contains(.staticText) }.compactMap(\.accessibilityLabel)
        XCTAssertTrue(shown.contains("Reconnect to open it again."), "the panel said \(shown)")
        let events = RedrawAppProbe.events(since: start)
        let failure = try XCTUnwrap(events.first { $0.name == "pane.presentationFailed" }, "\(events)")
        XCTAssertEqual(failure["cause"], "first_frame_timeout", "\(failure)")
        XCTAssertEqual(failure["published"], "false", "\(failure)")
    }
}
