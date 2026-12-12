import XCTest

/// Something that just failed and may work on another try shows as one toast at the top, and goes by itself.
final class ToastUITests: VoiceMuxUITestCase {
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAFailedSplitShowsAToastAtTheTop() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
                #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_FAIL"] = "split-window"
            launchSeededSimulatorTerminal()

            app.buttons["terminal.navigation"].tap()
            let window = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'"
            )).firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 3))
            window.tap()
            let split = app.buttons["terminal.navigation.split-right"]
            XCTAssertTrue(split.waitForExistence(timeout: 2))
            split.tap()

            let toast = app.descendants(matching: .any)["toast"].firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "no toast")
            XCTAssertEqual(app.staticTexts["toast.text"].firstMatch.label, "Couldn’t split the pane")
            XCTAssertLessThan(toast.frame.minY, app.windows.firstMatch.frame.midY, "the toast isn't at the top")
            let title = app.buttons["terminal.navigation.title"]
            XCTAssertGreaterThanOrEqual(toast.frame.minY, title.frame.maxY, "the toast covers the top bar")
            attach("split-failed-\(theme)")
            XCTAssertTrue(toast.waitForNonExistence(timeout: 6), "the toast didn't go by itself")
        }
    }

    /// A failed save is a toast over Settings with Try Again, not an alert; Try Again saves the change.
    func testAFailedSettingsSaveIsAToastWithTryAgain() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS"] = "once"
        app.launch()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        let toggle = app.switches["settings.predict-typing"]
        scrollSettings { toggle.exists && toggle.isHittable }
        toggle.switches.firstMatch.tap()

        let action = app.buttons["toast.action"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), "no toast")
        XCTAssertEqual(action.label, "Try Again")
        XCTAssertEqual(app.staticTexts["toast.text"].firstMatch.label, "Settings weren’t saved")
        XCTAssertFalse(app.alerts.firstMatch.exists, "an alert showed too")
        attach("settings-save-failed")

        // The store fails once: Try Again saves, and no second failure follows.
        action.tap()
        let toast = app.descendants(matching: .any)["toast"].firstMatch
        XCTAssertTrue(toast.waitForNonExistence(timeout: 3), "Try Again left the toast")
        XCTAssertFalse(toast.waitForExistence(timeout: 2), "Try Again failed too")
    }

    /// The toast's window takes touches only on the toast: a control beside it, under its row, still works while it
    /// shows.
    func testTouchesBesideTheToastReachTheControlsUnderIt() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS"] = "once"
        app.launch()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        let theme = app.descendants(matching: .any)["settings.theme"]
        let latte = theme.buttons["Latte"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(latte) }, "the theme picker isn't on screen")
        // The first change fails, which puts the toast up at the top, over the form.
        latte.tap()
        let toast = app.descendants(matching: .any)["toast"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "no toast")

        let dracula = theme.buttons["Dracula"]
        let besideToast = CGPoint(x: dracula.frame.maxX - 8, y: dracula.frame.midY)
        XCTAssertFalse(toast.frame.contains(besideToast), "the toast covers all of Dracula: \(toast.frame)")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: besideToast.x, dy: besideToast.y)).tap()
        XCTAssertTrue(toast.exists, "the tap went to the toast's window and closed it")
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: dracula)
        XCTAssertEqual(
            XCTWaiter().wait(for: [selected], timeout: 3), .completed,
            "the tap beside the toast didn't reach the theme picker"
        )
    }
}
