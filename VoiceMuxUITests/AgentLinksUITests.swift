import XCTest

/// The agent opens the newest link the pane printed (`open_link`), on the `open-link-on-start` script: from the half
/// drawer, the preview opens over the terminal as a tap on the path opens it, and the agent steps down to the pill.
final class AgentLinksUITests: AgentUITestCase {
    func testTheAgentOpensTheNewestLinkInThePreviewFromThePill() {
        // Each line ends with the path, short enough not to wrap, so the capture prints it whole.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "30"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"] = "30"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_END"] = " /srv/plan.md"
        app.launchEnvironment["VOICEMUX_UI_TEST_PREVIEW_STUBS"] = "1"
        launchWithAgentScript(
            "open-link-on-start", tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        )
        startAgentDocked()
        let drawerStop = app.buttons["agent.drawer.stop"]
        XCTAssertTrue(drawerStop.waitForExistence(timeout: 8), "the agent didn't open the half drawer")

        let title = app.descendants(matching: .any)["terminal.preview.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 12), "open_link opened no preview")
        XCTAssertTrue(title.label.contains("plan.md"), "preview title: \(title.label)")
        XCTAssertTrue(drawerStop.waitForNonExistence(timeout: 5), "the agent stayed in the half drawer")
    }
}
