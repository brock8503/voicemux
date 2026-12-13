import XCTest

/// When the server's tmux config can't be read, Settings' tmux section says so in a warning line, with Try Again.
final class TmuxConfigReadFailureUITests: VoiceMuxUITestCase {
    func testAnUnreadableTmuxConfigShowsAWarningLineWithTryAgain() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
        // The first read works, so Settings has a tmux config to show; the read on coming back to the front, and
        // Try Again's, fail.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_CONFIG_READS_THAT_WORK"] = "1"
        launchSeededSimulatorTerminal()

        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 5) || app.wait(for: .runningBackgroundSuspended, timeout: 5)
        )
        app.activate()
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the terminal didn't come back")
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2), "no Settings on the servers")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings didn't open")

        let warning = app.descendants(matching: .any)["settings.tmux.read-failed"].firstMatch
        XCTAssertTrue(revealInSettings(warning), "no warning line in the tmux section")
        XCTAssertTrue(
            warning.label.contains("Couldn’t read the server’s tmux config."), "the line says: \(warning.label)"
        )
        let problems = app.descendants(matching: .any)["settings.tmuxProblems"].firstMatch
        XCTAssertEqual(problems.value as? String, "No problems in the earlier copy")
        let retry = app.buttons["settings.tmux.read-failed.retry"]
        XCTAssertTrue(retry.exists, "no Try Again with a session open")
        retry.tap()
        XCTAssertTrue(warning.waitForExistence(timeout: 3), "a read that still fails lost the line")
    }
}
