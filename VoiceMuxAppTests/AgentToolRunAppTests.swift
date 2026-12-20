import UIKit
import XCTest
@testable import VoiceMux

/// What the agent's tools do on screen: it finishes a long run of steps with the drawer following it (was
/// AgentLongToolRunUITests), and outlines a pane that needs approval at the pane's size for VoiceOver (was
/// AgentApprovalOutlineAccessibilityUITests).
@MainActor
final class AgentToolRunAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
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
}
