import XCTest

/// The agent scrolls the user's view of the pane (`scroll_terminal`), on the `scroll-back-on-start` script: up two
/// pages, to the line it was asked for, then back to the bottom. Before the tool the agent had no way to move the
/// viewport at all.
final class AgentScrollUITests: AgentUITestCase {
    func testTheAgentScrollsTheUsersView() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "200"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        launchWithAgentScript(
            "scroll-back-on-start", tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        )
        startAgentDocked()
        let toBottom = app.buttons["terminal.scrollToBottom"]
        let position = app.descendants(matching: .any)["terminal.scroll.position"].firstMatch

        XCTAssertTrue(toBottom.waitForExistence(timeout: 10), "the agent's scroll up didn't move the view")
        XCTAssertGreaterThan(rowsAboveBottom(position), 0, "position: \(position.value ?? "")")

        // Line 60 of 200 is in view. In the history the probe's top row is the view's own top row (at the bottom
        // it is the tall grid's, line 119), and its rows-above count leaves out the tall grid's region, so judge by
        // the row: line 60 sits in the top 30 rows, which stay above the dock on any phone.
        let found = waitForValue(of: position, timeout: 8) { value in
            guard let top = value.split(separator: "|").last?.split(separator: " ").last.flatMap({ Int($0) })
            else { return false }
            return (31...60).contains(top)
        }
        XCTAssertTrue(found, "the view didn't go to line 60: \(position.value ?? "")")

        XCTAssertTrue(toBottom.waitForNonExistence(timeout: 8), "the agent didn't take the view back to the bottom")
    }

    private func rowsAboveBottom(_ position: XCUIElement) -> Int {
        let value = position.value as? String ?? ""
        return Int(value.split(separator: "/").first ?? "") ?? 0
    }

    private func waitForValue(
        of element: XCUIElement, timeout: TimeInterval, until condition: (String) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(element.value as? String ?? "") { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }
}
