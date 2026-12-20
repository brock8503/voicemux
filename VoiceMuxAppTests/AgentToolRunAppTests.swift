import UIKit
import XCTest
@testable import VoiceMux

/// What the agent's tools do on screen: it scrolls the user's view of the pane (was AgentScrollUITests), finishes a
/// long run of steps with the drawer following it (was AgentLongToolRunUITests), and outlines a pane that needs
/// approval at the pane's size for VoiceOver (was AgentApprovalOutlineAccessibilityUITests).
@MainActor
final class AgentToolRunAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    /// On the `scroll-back-on-start` script: up two pages, to the line it was asked for, then back to the bottom.
    func testTheAgentScrollsTheUsersView() {
        AgentAppLaunch.launch(
            script: "scroll-back-on-start",
            options: AgentAppLaunch.Options(tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#),
            environment: ["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "200", "VOICEMUX_UI_TEST_SCROLL_POSITION": "1"]
        )
        AgentAppLaunch.startDocked()

        XCTAssertNotNil(
            AXDriver.waitFor("terminal.scrollToBottom", timeout: 10), "the agent's scroll up didn't move the view"
        )
        XCTAssertGreaterThan(rowsAboveBottom(), 0, "position: \(position())")

        // Line 60 of 200 is in view: in the history the probe's top row is the view's own top row, so judge by the
        // row; line 60 sits in the top 30 rows.
        let found = AppHarness.spin(timeout: 8) {
            guard let top = self.position().split(separator: "|").last?.split(separator: " ").last
                .flatMap({ Int($0) }) else { return false }
            return (31...60).contains(top)
        }
        XCTAssertTrue(found, "the view didn't go to line 60: \(position())")

        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 8),
            "the agent didn't take the view back to the bottom"
        )
    }

    /// 25 reads, each with a line from the agent: every card finishes, and the drawer keeps the latest line in view.
    func testTwentyFiveToolStepsFinishAndTheDrawerFollowsTheLatest() {
        AgentAppLaunch.launch(
            script: "long-tool-run", recordControl: true,
            options: AgentAppLaunch.Options(
                // The UI test types "go" in the drawer; typed text doesn't reach the composer's draft in process.
                autoSend: "go",
                controlReplies: ["readPane": ["pane": "%0", "text": "$ make test\nok", "truncated": false]]
            )
        )
        AgentAppLaunch.openDrawer()
        guard let last = AXDriver.waitFor("All 25 steps are done.", timeout: 30) else {
            return XCTFail("the run never finished")
        }
        AppHarness.attachScreenshot("drawer after 25 steps", to: self)

        XCTAssertTrue(AXDriver.isHittable(last), "the drawer didn't follow the run to its last line")
        let done = AppHarness.spin(timeout: 3) {
            AXDriver.find("agent.tool.s25.status")?.accessibilityLabel?.contains("done") == true
        }
        XCTAssertTrue(done, "step 25 isn't done")
        let readPanes = AgentAppLaunch.probe("agent.debug.calls").filter { $0.hasPrefix("readPane(") }
        XCTAssertEqual(readPanes.count, 25, "calls: \(readPanes)")
    }

    /// The outline is drawn along the pane's edges by its own stroke, but VoiceOver finds "needs approval" as the
    /// whole pane, not only its chip.
    func testTheApprovalOutlineIsThePanesSizeForVoiceOver() {
        AgentAppLaunch.launch(script: "run-command-needs-approval", recordControl: true)
        AgentAppLaunch.startDocked()
        let review = AppHarness.spin(timeout: 3) {
            AXDriver.find("agent.dock.line")?.accessibilityLabel?.contains("Tap to review") == true
        }
        XCTAssertTrue(review, "no Tap to review")
        XCTAssertTrue(AXDriver.tap("agent.dock"))

        guard let outline = AXDriver.waitFor("agent.highlight", timeout: 3) else {
            return XCTFail("the pane isn't outlined")
        }
        let window = AppHarness.root?.bounds ?? .zero
        let frame = outline.accessibilityFrame
        XCTAssertGreaterThan(frame.width, window.width * 0.6, "the outline is \(frame)")
        XCTAssertGreaterThan(frame.height, 100, "the outline is \(frame)")
    }

    private func position() -> String {
        AXDriver.find("terminal.scroll.position")?.accessibilityValue ?? ""
    }

    private func rowsAboveBottom() -> Int {
        Int(position().split(separator: "/").first ?? "") ?? 0
    }
}
