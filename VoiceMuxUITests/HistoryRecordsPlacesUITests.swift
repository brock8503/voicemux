import XCTest

/// History lists the windows the user really went to: a first visit lists nothing, so the button opens the windows;
/// once a switch has had its second, the button opens History with the window left, and Flip goes back to it. In a
/// dark and a light theme, with stills for a person to look at.
final class HistoryRecordsPlacesUITests: VoiceMuxUITestCase {
    private let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0,1]},{"id":1,"index":1,"name":"logs","panes":[2]},"#
        + #"{"id":2,"index":2,"name":"build","panes":[3]}]"#

    private var menu: XCUIElement { app.descendants(matching: .any)["terminal.navigation.menu"] }
    private var title: XCUIElement { app.buttons["terminal.navigation.title"] }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func waitOn(_ name: String, _ why: String) {
        let onIt = NSPredicate { _, _ in self.title.label.hasSuffix(name) }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onIt, object: nil)], timeout: 5),
            .completed, "\(why): not on \(name) but \(title.label)"
        )
    }

    /// Stays put past History's one-second dwell.
    private func dwell() {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "dwell")], timeout: 1.5)
    }

    func testSwitchingWindowsFillsHistoryAndFlipGoesBackInADarkAndALightTheme() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = windows
            app.launchEnvironment["VOICEMUX_UI_TEST_PLACE_HISTORY"] = "1"
            launchSeededSimulatorTerminal()
            XCTAssertTrue(title.waitToExist(timeout: 10))
            waitOn("editor", "launch")
            dwell()

            // A first visit: nothing to go back to, so the button opens the windows.
            app.buttons["terminal.navigation"].tap()
            XCTAssertTrue(menu.waitToExist(timeout: 3), "the button didn't open the menu")
            let logs = app.buttons["terminal.navigation.window.logs.connect"]
            XCTAssertTrue(logs.waitToExist(timeout: 3), "\(theme): a first visit didn't open the windows")
            XCTAssertFalse(app.buttons["terminal.navigation.flip"].exists, "\(theme): Flip on a first visit")
            logs.tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "choosing logs left the menu open")
            waitOn("logs", "the windows menu")
            dwell()

            // Settled on logs: History lists editor, the window left.
            app.buttons["terminal.navigation"].tap()
            let editor = app.buttons["terminal.navigation.history.editor"]
            XCTAssertTrue(editor.waitToExist(timeout: 3), "\(theme): History doesn't list editor")
            XCTAssertFalse(app.buttons["terminal.navigation.history.logs"].exists, "the window on screen is listed")
            XCTAssertTrue(app.buttons["terminal.navigation.flip"].exists, "\(theme): no Flip")
            shoot("\(theme) history after a switch")

            app.buttons["terminal.navigation.flip"].tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "Flip left the menu open")
            waitOn("editor", "Flip")
            dwell()

            // Two Flips toggle: History now lists logs.
            app.buttons["terminal.navigation"].tap()
            XCTAssertTrue(
                app.buttons["terminal.navigation.history.logs"].waitToExist(timeout: 3),
                "\(theme): after Flip, History doesn't list logs"
            )
            shoot("\(theme) history after flip")
        }
    }
}
