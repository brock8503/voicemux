import UIKit
import XCTest
@testable import VoiceMux

/// The agent opens the newest link the pane printed (`open_link`), on the `open-link-on-start` script: from the half
/// drawer, the preview opens over the terminal and the agent steps down to the pill (was AgentLinksUITests).
@MainActor
final class AgentLinksAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTheAgentOpensTheNewestLinkInThePreviewFromThePill() {
        var options = AgentAppLaunch.Options()
        options.tmuxWindows = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        // Each line ends with the path, short enough not to wrap, so the capture prints it whole.
        AgentAppLaunch.launch(script: "open-link-on-start", options: options, environment: [
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "30", "VOICEMUX_UI_TEST_TMUX_LINE_WIDTH": "30",
            "VOICEMUX_UI_TEST_TMUX_LINE_END": " /srv/plan.md", "VOICEMUX_UI_TEST_PREVIEW_STUBS": "1"
        ])
        AgentAppLaunch.startDocked()
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer.stop", timeout: 8), "the agent didn't open the half drawer")

        guard let title = AXDriver.waitFor("terminal.preview.title", timeout: 12) else {
            return XCTFail("open_link opened no preview")
        }
        XCTAssertTrue(title.accessibilityLabel?.contains("plan.md") == true, "title: \(title.accessibilityLabel ?? "")")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer.stop", timeout: 5), "the agent stayed in the half drawer")
    }
}
