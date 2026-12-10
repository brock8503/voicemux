import XCTest

/// Screenshots of the setup wizard's screens, for the user to see beside the mocks. Skipped unless
/// `TEST_RUNNER_VOICEMUX_SETUP_SCREENSHOTS` names a directory; each screen is written there as
/// `<screen>-<theme>-<portrait|landscape>.png`, in Dracula and Latte. Latte is the tmux plugin's theme and needs a
/// session to carry it; a screen shown before any session uses VoiceMux Light instead. Each step lane adds its own.
final class SetupScreenshotTests: VoiceMuxUITestCase {
    enum Theme: String {
        case dracula
        /// The tmux plugin's Latte, through the session's tmux options.
        case latte
        /// For screens with no session to carry Latte.
        case voicemuxLight
    }

    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let path = ProcessInfo.processInfo.environment["VOICEMUX_SETUP_SCREENSHOTS"], !path.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_VOICEMUX_SETUP_SCREENSHOTS to a directory to take these.")
        }
        directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }

    func testWelcome() throws {
        try captureBeforeAnySession("welcome", environment: ["VOICEMUX_UI_TEST_SETUP": "firstLaunch"]) {
            self.waitFor("setup.page.welcome")
        }
    }

    func testPlaceholderStep() throws {
        try captureBeforeAnySession("step-placeholder", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.waitFor("setup.page.server.placeholder")
        }
    }

    func testDoneWithSkippedSteps() throws {
        let environment = [
            "VOICEMUX_UI_TEST_SETUP_START": "tmuxPlugin",
            "VOICEMUX_UI_TEST_SETUP_OUTCOMES": "server=skipped,voice=skipped,tour=skipped,appearance=done",
        ]
        try captureBeforeAnySession("done-skipped", environment: environment) {
            self.waitFor("setup.page.tmuxPlugin.placeholder")
            self.app.buttons["setup.skip"].tap()
            self.waitFor("setup.page.done")
        }
    }

    func testFocusedHeaderInDracula() throws {
        try capture("focused-header", theme: .dracula, environment: ["VOICEMUX_UI_TEST_SETUP_FOCUSED": "voice"]) {
            self.waitFor("setup.page.voice.placeholder")
        }
    }

    /// Settings over a terminal, so Latte comes from the session's tmux options: its top, with Run setup again and
    /// the Server row, and further down, the tmux and voice rows.
    func testSettingsRows() throws {
        for theme in [Theme.dracula, .latte] {
            try capture("settings-top", theme: theme, environment: [:], seeded: true) {
                self.openSettingsOverTheTerminal()
            }
            try capture("settings-tmux-voice", theme: theme, environment: [:], seeded: true) {
                self.openSettingsOverTheTerminal()
                let voice = self.app.descendants(matching: .any)["settings.setup.voice"].firstMatch
                self.scrollToSetUpVoice(voice)
            }
        }
    }

    /// A focused wizard from Settings over a terminal, in Latte: opened in portrait, where the row takes a tap,
    /// then turned.
    func testFocusedHeaderInLatte() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        openSettingsOverTheTerminal()
        let voice = app.descendants(matching: .any)["settings.setup.voice"].firstMatch
        scrollToSetUpVoice(voice)
        voice.tap()
        waitFor("setup.page.voice.placeholder")
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            let file = directory.appendingPathComponent("focused-header-latte-\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
        }
    }

    /// Swipes in the form's middle: in landscape, `scrollSettings`' drag at the leading edge lands in the inset, and
    /// frames don't say where the screen's edges are, so this stops at the first swipe that shows the row, and
    /// swipes back if one went past it.
    private func scrollToSetUpVoice(_ voice: XCUIElement) {
        for _ in 0..<40 where !(voice.exists && voice.isHittable) {
            settingsForm.swipeUp(velocity: .slow)
        }
        for _ in 0..<40 where !(voice.exists && voice.isHittable) {
            settingsForm.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(voice.exists && voice.isHittable, "no Set up voice row")
    }

    private func openSettingsOverTheTerminal() {
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5))
    }

    // Step 1, Connect a server.

    func testServerStep() throws {
        try captureBeforeAnySession("server-connect", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.waitFor("setup.page.server.connect")
        }
        try captureBeforeAnySession("server-checked", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.connectTheServerStep()
        }
        let missing = ["VOICEMUX_UI_TEST_SETUP_START": "server", "VOICEMUX_UI_TEST_TMUX_MISSING": "1"]
        try captureBeforeAnySession("server-tmux-missing", environment: missing) {
            self.connectTheServerStep()
        }
    }

    /// The focused Server wizard's three pages, from Settings over a session: opened in portrait, then turned.
    func testFocusedServerPages() throws {
        for theme in [Theme.dracula, .latte] {
            app.terminate()
            app.launchEnvironment = [:]
            switch theme {
            case .latte: app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
            default: app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.rawValue
            }
            XCUIDevice.shared.orientation = .portrait
            launchSeededSimulatorTerminal()
            openSettingsOverTheTerminal()
            let row = app.descendants(matching: .any)["settings.setup.server"].firstMatch
            scrollToSetUpVoice(row)
            row.tap()
            waitFor("setup.page.server.where")
            typeServer()
            try shootBothWays("server-where-\(theme.rawValue)")
            app.buttons["setup.primary"].tap()
            waitFor("setup.page.server.key")
            try shootBothWays("server-key-\(theme.rawValue)")
            app.buttons["setup.primary"].tap()
            waitFor("setup.page.server.check")
            app.buttons["setup.primary"].tap()
            waitFor("setup.server.check.connected")
            try shootBothWays("server-check-\(theme.rawValue)")
        }
    }

    private func typeServer() {
        for (identifier, text) in [("setup.server.host", "mac-mini.local"), ("setup.server.user", "kyle")] {
            let field = app.textFields[identifier]
            XCTAssertTrue(field.waitForExistence(timeout: 5), "no \(identifier)")
            field.tap()
            field.typeText(text)
        }
    }

    private func connectTheServerStep() {
        waitFor("setup.page.server.connect")
        typeServer()
        app.buttons["setup.primary"].tap()
        waitFor("setup.server.check.tmux")
    }

    /// The screen as it is, in portrait and then landscape, named `<name>-<orientation>.png`, back in portrait after.
    private func shootBothWays(_ name: String) throws {
        for (orientation, label) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(name)-\(label).png"))
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// A screen shown before any session: Dracula and VoiceMux Light, each in portrait and landscape.
    func captureBeforeAnySession(
        _ screen: String, environment: [String: String], show: @escaping () -> Void
    ) throws {
        for theme in [Theme.dracula, .voicemuxLight] {
            try capture(screen, theme: theme, environment: environment, show: show)
        }
    }

    /// Launches with `environment` in `theme`, brings the screen up with `show`, and writes it in both orientations.
    func capture(
        _ screen: String, theme: Theme, environment: [String: String], seeded: Bool = false,
        show: @escaping () -> Void
    ) throws {
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            app.terminate()
            XCUIDevice.shared.orientation = orientation
            app.launchEnvironment = environment
            switch theme {
            case .dracula, .voicemuxLight:
                app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.rawValue
            case .latte:
                app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
            }
            if seeded {
                launchSeededSimulatorTerminal()
            } else {
                launchSimulatorApp()
            }
            show()
            // Let the wizard's cover finish sliding in.
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            let file = directory.appendingPathComponent("\(screen)-\(theme.rawValue)-\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
        }
    }

    func waitFor(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            app.descendants(matching: .any)[identifier].firstMatch.waitForExistence(timeout: 10),
            "no \(identifier)", file: file, line: line
        )
    }
}
