import XCTest

/// Setup's tmux plugin step against the fake server answers (`VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN`), on the seeded
/// server: the exact change, the confirmation, the result, a failure, and the focused wizard's installed badge.
final class SetupTmuxPluginUITests: VoiceMuxUITestCase {
    private var header: XCUIElement { app.staticTexts["setup.header"] }
    private var primary: XCUIElement { app.buttons["setup.primary"] }
    private var change: XCUIElement { app.descendants(matching: .any)["setup.tmuxPlugin.change"].firstMatch }

    private func launch(_ outcome: String, focused: Bool = false) {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment[focused ? "VOICEMUX_UI_TEST_SETUP_FOCUSED" : "VOICEMUX_UI_TEST_SETUP_START"] =
            focused ? "tmux" : "tmuxPlugin"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"] = outcome
        app.launch()
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no wizard")
    }

    /// Waits for the primary button to read `label`, as it does once the fake answers.
    private func waitForPrimary(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while primary.label != label, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(primary.label, label, file: file, line: line)
    }

    /// Install plugin, then the confirmation's Back Up and Install.
    private func installAndConfirm() {
        primary.tap()
        // The dialog can list its button twice (a sheet and its popover); either works.
        let confirm = app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "setup.tmuxPlugin.confirm", "Back Up and Install")
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "no confirmation")
        confirm.tap()
    }

    func testWithTPMShowsTheLineConfirmsAndFinishes() {
        launch("tpm")
        XCTAssertTrue(header.label.contains("Setup · 5 of 6"), "header read \(header.label)")
        waitForPrimary("Install plugin")
        XCTAssertTrue(change.label.contains("set -g @plugin 'brock8503/tmux-voicemux-plugin'"), "read \(change.label)")
        XCTAssertTrue(change.label.contains("install_plugins"), "read \(change.label)")

        installAndConfirm()
        let result = app.descendants(matching: .any)["setup.tmuxPlugin.result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), "no result")
        XCTAssertTrue(result.label.contains("Installed."), "read \(result.label)")
        waitForPrimary("Continue")
        primary.tap()

        XCTAssertTrue(app.descendants(matching: .any)["setup.page.done"].firstMatch.waitForExistence(timeout: 5))
        let row = app.descendants(matching: .any)["setup.done.row.tmuxPlugin"].firstMatch
        XCTAssertEqual(row.value as? String, "done")
    }

    func testWithoutTPMShowsTheCloneAndRunShellLine() {
        launch("noTpm")
        waitForPrimary("Install plugin")
        XCTAssertTrue(change.label.contains("git clone"), "read \(change.label)")
        XCTAssertTrue(change.label.contains("run-shell"), "read \(change.label)")
    }

    func testAlreadyInstalledOffersContinue() {
        launch("installed")
        waitForPrimary("Continue")
        XCTAssertFalse(change.exists, "showed a change for an installed plugin")
        let status = app.descendants(matching: .any)["setup.tmuxPlugin.status"].firstMatch
        XCTAssertTrue(status.label.contains("tmux-voicemux-plugin installed"), "read \(status.label)")
    }

    func testAFailedInstallKeepsThePageAndOffersTryAgain() {
        launch("failed")
        waitForPrimary("Install plugin")
        installAndConfirm()
        waitForPrimary("Try Again")
        XCTAssertEqual(app.buttons["setup.secondary"].label, "Not now")
        let failure = app.descendants(matching: .any)["setup.tmuxPlugin.failure"].firstMatch
        XCTAssertTrue(failure.label.contains("Your config is unchanged."), "read \(failure.label)")
    }

    func testFocusedWizardFromSettingsShowsInstalledAfterward() {
        launch("tpm", focused: true)
        XCTAssertTrue(header.label.contains("tmux plugin · 1 of 3"), "header read \(header.label)")
        waitForPrimary("Next")
        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "tmux plugin · 2 of 3", timeout: 3), "header read \(header.label)")
        waitForPrimary("Install plugin")
        installAndConfirm()
        waitForPrimary("Next")
        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "tmux plugin · 3 of 3", timeout: 3), "header read \(header.label)")
        waitForPrimary("Done")
        primary.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["setup.wizard"].firstMatch.waitForNonExistence(timeout: 5),
            "the wizard stayed up"
        )

        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5))
        let row = app.descendants(matching: .any)["settings.setup.tmux"].firstMatch
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "no Install the plugin row")
        XCTAssertEqual(row.value as? String, "installed")
    }
}
