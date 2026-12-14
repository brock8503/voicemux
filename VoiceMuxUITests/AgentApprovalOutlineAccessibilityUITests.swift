import XCTest

/// The approval outline is drawn along the pane's edges by its own stroke, but VoiceOver still finds "needs
/// approval" as the whole pane, not only its chip.
@MainActor
final class AgentApprovalOutlineAccessibilityUITests: AgentUITestCase {
    func testTheApprovalOutlineIsThePanesSizeForVoiceOver() {
        launchWithAgentScript("run-command-needs-approval", recordControl: true)
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitToExist(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Tap to review", timeout: 3))
        dock.tap()

        let outline = app.descendants(matching: .any)["agent.highlight"].firstMatch
        XCTAssertTrue(outline.waitToExist(timeout: 3), "the pane isn't outlined")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(outline.frame.width, window.width * 0.6, "the outline is \(outline.frame)")
        XCTAssertGreaterThan(outline.frame.height, 100, "the outline is \(outline.frame)")
    }
}
