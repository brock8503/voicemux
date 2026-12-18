import XCTest

/// The terminal title beside a long window name: the session, shortened to its least ("u…st"), is drawn
/// whole, not cut again by SwiftUI to "u……". The title's font is monospaced, so the session's four
/// characters measure four sixths of the pane's " › zsh".
@MainActor
final class TerminalTitleLongWindowUITests: AgentUITestCase {
    private let longWindows =
        #"[{"id":0,"index":0,"name":"a-really-long-window-name-for-the-deploy-pipeline","panes":[0]}]"#

    func testTheShortenedSessionIsDrawnWholeAtTheDefaultTextSize() {
        assertSessionDrawnWhole(size: nil)
    }

    func testTheShortenedSessionIsDrawnWholeAtAccessibilityLarge() {
        assertSessionDrawnWhole(size: "AccessibilityL")
    }

    private func assertSessionDrawnWhole(size: String?) {
        if let size {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
        }
        launchWithAgentScript("echo", tmuxWindows: longWindows)
        let session = app.buttons["terminal.navigation.title.session"]
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 15), "The title shows no pane")
        XCTAssertTrue(session.exists, "The title shows no session")
        let perCharacter = pane.frame.width / 6
        XCTAssertGreaterThanOrEqual(
            session.frame.width, perCharacter * 4 - 1,
            "The session is \(session.frame.width) pt wide, less than its 4 characters at \(perCharacter) pt"
        )
    }
}
