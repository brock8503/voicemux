import XCTest

/// Settings > Agent > Clear Agent Memory: the button and its confirmation name the agent's memory between calls,
/// not the user's chat history in Conversations, and none of the dialog's text is cut off.
@MainActor
final class AgentMemoryClearUITests: AgentUITestCase {
    func testTheClearButtonAndItsDialogNameTheAgentsMemory() throws {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        let clear = app.buttons["agent.settings.clear-history"]
        let reached = scrollSettings(maxDrags: 60) { isTappableInSettings(clear) }
        XCTAssertTrue(reached, "Settings has no clear button for the agent's memory")
        keepScreenshot(named: "memory-button")

        clear.tap()
        // iOS 26 shows the confirmation as a popover with no Cancel button.
        let confirm = app.buttons.matching(NSPredicate(format: "label IN %@", ["Clear Memory", "Clear History"]))
            .firstMatch
        XCTAssertTrue(confirm.waitToExist(timeout: 3), "the clear button didn't ask first")
        keepScreenshot(named: "memory-dialog")

        XCTAssertEqual(clear.label, "Clear Agent Memory")
        XCTAssertTrue(app.staticTexts["Clear Agent Memory?"].exists, "the dialog doesn't name the agent's memory")
        XCTAssertEqual(confirm.label, "Clear Memory", "the dialog's confirm button doesn't say Clear Memory")
        XCTAssertFalse(app.staticTexts["Clear Conversation History?"].exists)
        try auditTheDialogsText()
    }

    /// Fails on text in the dialog the audit finds clipped: its message once ran past the popover's height.
    private func auditTheDialogsText() throws {
        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.textClipped]) { issue in
            let label = issue.element?.label ?? ""
            if label.contains("agent's memory") || label.hasPrefix("Clear ") { issues.append(label) }
            return true
        }
        XCTAssertEqual(issues, [], "the dialog's text is cut off")
    }

    private func keepScreenshot(named name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
