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

    func testFocusedHeader() throws {
        try captureBeforeAnySession("focused-header", environment: ["VOICEMUX_UI_TEST_SETUP_FOCUSED": "voice"]) {
            self.waitFor("setup.page.voice.placeholder")
        }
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
