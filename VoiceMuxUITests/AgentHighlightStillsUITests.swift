import XCTest

/// Stills of the agent's outlines on the terminal, for comparing how they look: the outline of a typing request
/// waiting for approval, and the outlines of what the agent reads, types into and opens. Each test also checks
/// its outline is there, so a still never shows a screen without one.
final class AgentHighlightStillsUITests: AgentUITestCase {
    /// `window-0` with panes %0 and %1 on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    func testTypingAwaitingApprovalStill() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "type make test",
            tmuxWindows: Self.windows
        )
        startAgentDocked()
        XCTAssertTrue(element("agent.highlight").waitToExist(timeout: 8), "calls: \(recordedControlCalls())")
        settleAndAttach("highlight-typing-approval")
    }

    func testTypingStill() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "type make test",
            controlReplies: ["typeText": [String: Any]()], controlReplyDelayMs: 20000, typeFreely: true,
            tmuxWindows: Self.windows
        )
        startAgentDocked()
        XCTAssertTrue(element("agent.typing-indicator").waitToExist(timeout: 5), "calls: \(recordedControlCalls())")
        settleAndAttach("highlight-typing")
    }

    func testReadingAPaneStill() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "read the other pane",
            typeFreely: true, tmuxWindows: Self.windows
        )
        startAgentDocked()
        XCTAssertTrue(element("agent.highlight.pane.%1").waitToExist(timeout: 5), "calls: \(recordedControlCalls())")
        settleAndAttach("highlight-read-pane")
    }

    func testOpeningAWindowStill() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "open a tests window",
            typeFreely: true, tmuxWindows: Self.windows
        )
        startAgentDocked()
        let tabs = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'agent.highlight.window.'"))
        XCTAssertTrue(tabs.firstMatch.waitToExist(timeout: 5), "calls: \(recordedControlCalls())")
        settleAndAttach("highlight-new-window")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Past any pulse or flash, then the screen as it holds.
    private func settleAndAttach(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
