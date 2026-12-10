import XCTest

/// The setup wizard's shell, with every step still a placeholder: first launch, Skip, Back, Done, and that no other
/// UI test ever meets it.
final class SetupWizardUITests: VoiceMuxUITestCase {
    private var wizard: XCUIElement { app.descendants(matching: .any)["setup.wizard"].firstMatch }
    private var header: XCUIElement { app.staticTexts["setup.header"] }

    private func launchFirstRun() {
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP"] = "firstLaunch"
        launchSimulatorApp()
        XCTAssertTrue(app.descendants(matching: .any)["setup.page.welcome"].firstMatch.waitForExistence(timeout: 10))
    }

    private func assertHeader(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(header.waitForExistence(timeout: 3), "no header", file: file, line: line)
        XCTAssertTrue(header.waitForLabel(containing: label, timeout: 3), "header read \(header.label)", file: file, line: line)
    }

    func testFirstLaunchShowsWelcomeAndISetItUpMyselfGoesHome() {
        launchFirstRun()
        XCTAssertTrue(app.staticTexts["Welcome to VoiceMux"].exists)
        XCTAssertEqual(app.buttons["setup.secondary"].label, "I'll set it up myself")

        app.buttons["setup.secondary"].tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "the wizard stayed up")
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
    }

    func testSkippingEveryStepReachesDoneListingThemSkipped() {
        launchFirstRun()
        app.buttons["setup.primary"].tap()
        assertHeader("Setup · 1 of 6")
        for number in 2...5 {
            app.buttons["setup.skip"].tap()
            assertHeader("Setup · \(number) of 6")
        }
        app.buttons["setup.skip"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["setup.page.done"].firstMatch.waitForExistence(timeout: 3))
        assertHeader("Setup · 6 of 6")
        XCTAssertFalse(app.buttons["setup.skip"].exists, "Done offers Skip")
        let voice = app.descendants(matching: .any)["setup.done.row.voice"].firstMatch
        XCTAssertEqual(voice.value as? String, "skipped")
        XCTAssertTrue(voice.label.contains("Voice skipped · set up later"), "read \(voice.label)")

        XCTAssertEqual(app.buttons["setup.primary"].label, "Done")
        app.buttons["setup.primary"].tap()
        XCTAssertTrue(wizard.waitForNonExistence(timeout: 5), "Done didn't close the wizard")
    }

    func testBackReturnsToThePreviousStepAndWelcome() {
        launchFirstRun()
        app.buttons["setup.primary"].tap()
        assertHeader("Setup · 1 of 6")
        app.buttons["setup.primary"].tap()
        assertHeader("Setup · 2 of 6")

        app.buttons["setup.back"].tap()
        assertHeader("Setup · 1 of 6")
        app.buttons["setup.back"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["setup.page.welcome"].firstMatch.waitForExistence(timeout: 3))
    }

    func testExistingUITestLaunchesNeverShowTheWizard() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(wizard.exists, "a UI test launch met the setup wizard")
        XCTAssertTrue(app.buttons["library.settings"].isHittable)
    }
}
