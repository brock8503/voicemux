import XCTest

/// The setup wizard's shell: first launch, and the focused and full wizards from Settings over a terminal. Skip, Back,
/// Done and that no other UI test meets the wizard are unit tests: SetupRunTests, SetupDonePageTests and
/// SetupLaunchPolicyTests.
final class SetupWizardUITests: VoiceMuxUITestCase {
    private var wizard: XCUIElement { app.descendants(matching: .any)["setup.wizard"].firstMatch }
    private var header: XCUIElement { app.staticTexts["setup.header"] }

    private func launchFirstRun() {
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP"] = "firstLaunch"
        launchSimulatorApp()
        XCTAssertTrue(app.descendants(matching: .any)["setup.page.welcome"].firstMatch.waitToExist(timeout: 10))
    }

    private func assertHeader(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(header.waitToExist(timeout: 3), "no header", file: file, line: line)
        XCTAssertTrue(header.waitForLabel(containing: label, timeout: 3), "header read \(header.label)", file: file, line: line)
    }

    func testFirstLaunchShowsWelcomeAndISetItUpMyselfGoesHome() {
        launchFirstRun()
        XCTAssertTrue(app.staticTexts["Welcome to VoiceMux"].exists)
        XCTAssertEqual(app.buttons["setup.secondary"].label, "I'll set it up myself")

        app.buttons["setup.secondary"].tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "the wizard stayed up")
        XCTAssertTrue(app.buttons["library.settings"].waitToExist(timeout: 5))
    }

    /// Settings shown as a sheet over a terminal presents the wizard itself: a group's row opens its focused wizard
    /// and Run setup again the full one, from step 1 with Close.
    func testFocusedWizardOpensFromSettingsOverATerminal() {
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5))

        let voice = app.descendants(matching: .any)["settings.setup.voice"].firstMatch
        XCTAssertTrue(scrollSettings { isTappableInSettings(voice) }, "no Set up voice row")
        XCTAssertTrue(voice.label.contains("Set up voice…"), "read \(voice.label)")
        voice.tap()
        // Whatever the Voice step's page count: the focused wizard's first page, which offers Close.
        assertHeader("Voice · 1 of ")
        app.buttons["setup.close"].tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "the focused wizard stayed up")
        XCTAssertTrue(settingsForm.exists)

        let again = app.descendants(matching: .any)["settings.setup.run-again"].firstMatch
        XCTAssertTrue(scrollSettings(back: true) { isClearOfSettingsBar(again) }, "no Run setup again row")
        again.tap()
        assertHeader("Setup · 1 of 6")
        XCTAssertTrue(app.buttons["setup.close"].exists)
        app.buttons["setup.close"].tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Close didn't close the wizard")
    }
}
