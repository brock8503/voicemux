import XCTest

/// Setup's tmux plugin step against the fake server answers (`VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN`), on the seeded
/// server: the confirmation, the result, an installed plugin, and the focused wizard's installed badge. A failed
/// install is an in-app test: SetupTmuxPluginFailureAppTests. The change a server without TPM gets is a unit test:
/// TmuxPluginSetupPlanTests.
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
        XCTAssertTrue(header.waitToExist(timeout: 10), "no wizard")
    }

    /// Waits for the primary button to read `label`, as it does once the fake answers.
    private func waitForPrimary(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while primary.label != label, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(primary.label, label, file: file, line: line)
    }

    func testAlreadyInstalledOffersContinue() {
        launch("installed")
        waitForPrimary("Continue")
        XCTAssertFalse(change.exists, "showed a change for an installed plugin")
        let status = app.descendants(matching: .any)["setup.tmuxPlugin.status"].firstMatch
        XCTAssertTrue(status.label.contains("tmux-voicemux-plugin installed"), "read \(status.label)")
    }
}
