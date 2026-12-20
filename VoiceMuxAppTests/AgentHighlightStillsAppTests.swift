import UIKit
import XCTest
@testable import VoiceMux

/// Stills of the agent's outlines on the terminal, for comparing how they look; each test also checks its outline
/// is there, so a still never shows a screen without one (was AgentHighlightStillsUITests).
@MainActor
final class AgentHighlightStillsAppTests: XCTestCase {
    /// `window-0` with panes %0 and %1 on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testTypingAwaitingApprovalStill() {
        launch(AgentAppLaunch.Options(highlightLingerMs: 30000, autoSend: "type make test"))
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight", timeout: 8), "calls: \(calls())")
        settleAndAttach("highlight-typing-approval")
    }

    func testTypingStill() {
        launch(AgentAppLaunch.Options(
            highlightLingerMs: 30000, autoSend: "type make test", controlReplies: ["typeText": [String: Any]()],
            controlReplyDelayMs: 20000, typeFreely: true
        ))
        XCTAssertNotNil(AXDriver.waitFor("agent.typing-indicator", timeout: 5), "calls: \(calls())")
        settleAndAttach("highlight-typing")
    }

    func testReadingAPaneStill() {
        launch(AgentAppLaunch.Options(highlightLingerMs: 30000, autoSend: "read the other pane", typeFreely: true))
        XCTAssertNotNil(AXDriver.waitFor("agent.highlight.pane.%1", timeout: 5), "calls: \(calls())")
        settleAndAttach("highlight-read-pane")
    }

    func testOpeningAWindowStill() {
        launch(AgentAppLaunch.Options(highlightLingerMs: 30000, autoSend: "open a tests window", typeFreely: true))
        let outlined = AppHarness.spin(timeout: 5) {
            // A tab goes by its index once tmux has said it, else by its id (`AgentHighlightModel.windowKey`).
            (0..<10).contains { index in
                ["\(index)", "@\(index)"].contains { AXDriver.find("agent.highlight.window.\($0)") != nil }
            }
        }
        XCTAssertTrue(outlined, "no window tab outlined; calls: \(calls())")
        settleAndAttach("highlight-new-window")
    }

    private func launch(_ options: AgentAppLaunch.Options) {
        var options = options
        options.tmuxWindows = Self.windows
        AgentAppLaunch.launch(script: "activity-highlight", recordControl: true, options: options)
        AgentAppLaunch.startDocked()
    }

    private func calls() -> [String] {
        AgentAppLaunch.probe("agent.debug.calls")
    }

    /// Past any pulse or flash, then the screen as it holds.
    private func settleAndAttach(_ name: String) {
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot(name, to: self)
    }
}
