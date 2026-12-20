import UIKit
import XCTest
@testable import VoiceMux

/// A pane that closes takes its outline with it, while the action on it still lingers (was AgentUITests'
/// testHighlightDropsWhenPaneFrameDisappears). The second message goes straight to the agent's session: typed
/// text doesn't reach the composer in process.
@MainActor
final class AgentHighlightDropAppTests: XCTestCase {
    /// `window-0` with panes %0 and %1 side by side, on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testHighlightDropsWhenPaneFrameDisappears() {
        var options = AgentAppLaunch.Options()
        // The read lingers through the close, so only the pane's frame going can take its outline away.
        options.highlightLingerMs = 30000
        options.autoSend = "read the other pane"
        options.controlReplies = ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        options.tmuxWindows = Self.windows
        AgentAppLaunch.launch(script: "activity-highlight", recordControl: true, options: options)
        AgentAppLaunch.startDocked()
        guard AXDriver.waitFor("agent.highlight.pane.%1", timeout: 4) != nil else {
            return XCTFail("calls: \(calls())")
        }
        XCTAssertEqual(AXDriver.find("agent.highlight.pane.%1")?.accessibilityValue, "reading")

        XCTAssertTrue(AXDriver.tap("agent.dock"), "no agent bar")
        guard let session = AppHarness.model?.agent else { return XCTFail("no agent session") }
        Task { await session.send("close the other pane") }
        XCTAssertTrue(waitForStillFrame("agent.approval.c1.run"), "no approval to run")
        XCTAssertNotNil(AXDriver.find("agent.highlight"), "the pane isn't outlined for approval")

        XCTAssertTrue(TouchDriver.tap("agent.approval.c1.run"))
        let closed = AppHarness.spin(timeout: 3) { self.calls().contains { $0.hasPrefix("closePane(%1)") } }
        XCTAssertTrue(closed, "calls: \(calls())")
        let done = AppHarness.spin(timeout: 3) {
            AXDriver.find("agent.tool.c1.status")?.accessibilityLabel?.contains("done") == true
        }
        XCTAssertTrue(done, "close_pane never finished")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.highlight.pane.%1", timeout: 2), "the outline outlived its pane")
        XCTAssertNil(AXDriver.find("agent.highlight"))
        XCTAssertNil(AXDriver.find("agent.activity-chip"), "the closed pane went to the off-screen chip")
    }

    private func calls() -> [String] { AgentAppLaunch.probe("agent.debug.calls") }

    /// Waits until `key`'s element is hittable and its frame holds over three looks 0.2 s apart: the drawer's
    /// spring ends too slowly for waitForSettled, and a touch while it slides docks the drawer.
    private func waitForStillFrame(_ key: String, timeout: TimeInterval = 5) -> Bool {
        var frames: [CGRect] = []
        return AppHarness.spin(timeout: timeout) {
            guard let element = AXDriver.find(key), AXDriver.isHittable(element) else {
                frames = []
                return false
            }
            frames = Array((frames + [element.accessibilityFrame]).suffix(3))
            if frames.count == 3, frames.allSatisfy({ $0 == frames[0] }) { return true }
            AppHarness.spin(timeout: 0.2)
            return false
        }
    }
}
