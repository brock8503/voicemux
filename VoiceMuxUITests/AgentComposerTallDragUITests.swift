import XCTest

/// The drawer's composer has no height stops: a drag down on its grabber hides the keyboard even when a tall draft
/// sets its top above the middle of the screen (review-bf, the terminal's stops swallowed this drag).
@MainActor
final class AgentComposerTallDragUITests: AgentUITestCase {
    func testTheGrabberHidesTheKeyboardOverATallDraft() {
        launchWithAgentScript("echo", tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#)
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 3), "no drawer composer")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "the drawer's composer took no keyboard")
        continuePastKeyboardTutorial()
        field.typeText((1...8).map { "line \($0) of a long question" }.joined(separator: "\n"))
        let bar = app.descendants(matching: .any)["agent.composer.bounds"].firstMatch
        if bar.exists {
            XCTAssertLessThan(bar.frame.minY, app.windows.firstMatch.frame.midY, "too short to test: \(bar.frame)")
        }

        dragComposerGrabber(prefix: "agent.composer")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the grabber left the keyboard up")
    }
}
