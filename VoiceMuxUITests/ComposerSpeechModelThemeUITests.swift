import XCTest

/// The speech model picker in the app's theme: the Settings row, the list and Nano's download section, in a dark
/// and a light theme, the list at the largest text size and with Increase Contrast. The stills are for a person to
/// compare; the test checks the picker opens, downloads and deletes in each.
final class ComposerSpeechModelThemeUITests: VoiceMuxUITestCase {
    func testThePickerInADarkAndALightTheme() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            let row = openSpeechModelRow()
            attach("\(theme) settings row")
            row.tap()
            let apple = app.buttons["settings.speechModel.apple"]
            XCTAssertTrue(apple.waitToExist(timeout: 3), "the list didn't open")
            apple.tap()
            attach("\(theme) list")
            app.buttons["settings.speechModel.cohereNano"].tap()
            let delete = app.buttons["settings.speechModel.cohereNano.delete"]
            XCTAssertTrue(delete.waitToExist(timeout: 5), "Nano's download section didn't show")
            attach("\(theme) downloading")
            delete.tap()
            app.buttons["Delete"].firstMatch.tap()
            let appleSelected = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: apple)
            XCTAssertEqual(XCTWaiter.wait(for: [appleSelected], timeout: 5), .completed, "Apple isn't picked again")
        }
    }

    func testThePickerInADarkThemeAtTheLargestTextSize() {
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let row = openSpeechModelRow()
        attach("dracula settings row AX5")
        row.tap()
        XCTAssertTrue(app.buttons["settings.speechModel.apple"].waitToExist(timeout: 3), "the list didn't open")
        attach("dracula list AX5")
    }

    func testThePickerWithIncreaseContrastOn() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_CONTRAST"] = "high"
            openSpeechModelRow().tap()
            XCTAssertTrue(app.buttons["settings.speechModel.apple"].waitToExist(timeout: 3), "the list didn't open")
            attach("\(theme) list contrast")
        }
        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_CONTRAST"] = nil
    }

    private func openSpeechModelRow() -> XCUIElement {
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let row = app.buttons["settings.speechModel"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Speech model row isn't on screen")
        return row
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
