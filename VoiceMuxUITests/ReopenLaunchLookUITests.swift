import XCTest

/// Q9 (user, 2026-12-18, Q13 option a): a launch that reopens the last terminal goes from the system's launch screen
/// to the terminal's own "Opening session" and then the terminal; "Loading VoiceMux" never shows, not for a frame.
extension ReopenLastTerminalUITests {
    func testAReopenLaunchShowsOnlyOpeningSessionBeforeTheTerminal() {
        launchSeededSimulatorTerminal(sessionName: Self.sessionName)
        killInTheBackground()

        app.launchEnvironment["VOICEMUX_UI_TEST_SCREEN_HISTORY"] = "1"
        relaunchKeepingTheReopen()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 10),
                      "the terminal didn't open again")
        let history = app.descendants(matching: .any)["debug.screen-history"].firstMatch
        XCTAssertTrue(history.waitToExist(timeout: 5), "no screen history")
        let screens = (history.value as? String ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(Array(screens.prefix { $0 != "terminal" }), ["launch.opening-session"],
                       "launch showed more than Opening session before the terminal: \(screens)")
    }
}
