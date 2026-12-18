import XCTest

/// A terminal that was in front when the app went to the background, and was killed there, opens again on the next
/// launch; one the user had left for Home doesn't. The simulated tmux keeps its server and session across launches.
final class ReopenLastTerminalUITests: VoiceMuxUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        // The same saved server in every launch, so the remembered session is found again.
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_ID"] = "5E2A9C71-3B48-4D06-9F1E-A7C3D8B24E65"
    }

    /// The name the simulated tmux attaches under. Under another, the app adopts tmux's name after the attach, and the
    /// relaunch's seeded library, made again under the old name, has no session that matches.
    static let sessionName = "main"

    func testATerminalKilledInTheBackgroundOpensAgainOnLaunch() {
        launchSeededSimulatorTerminal(sessionName: Self.sessionName)
        killInTheBackground()

        relaunchKeepingTheReopen()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 10),
                      "the terminal didn't open again")
        // The agent is idle, as after a tapped Recent row: a reopen never starts a standby check-in.
        XCTAssertFalse(app.buttons.matching(identifier: "agent.dock.stop.standby").firstMatch.exists,
                       "the reopened session started standing by")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "reopened-terminal"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The relaunch goes straight to the terminal: Home never shows first, not even for a frame.
    func testAReopenShowsNoHomeBeforeTheTerminal() {
        launchSeededSimulatorTerminal(sessionName: Self.sessionName)
        killInTheBackground()

        app.launchEnvironment["VOICEMUX_UI_TEST_SCREEN_HISTORY"] = "1"
        relaunchKeepingTheReopen()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 10),
                      "the terminal didn't open again")
        let history = app.descendants(matching: .any)["debug.screen-history"].firstMatch
        XCTAssertTrue(history.waitToExist(timeout: 5), "no screen history")
        // What launch shows while the library loads isn't a screen of the app's (`LaunchLook`).
        let screens = (history.value as? String ?? "").split(separator: ",").map(String.init)
            .filter { !$0.hasPrefix("launch.") }
        XCTAssertEqual(screens.first, "terminal", "the first screen shown wasn't the terminal: \(screens)")
        XCTAssertFalse(screens.contains("home"), "Home showed before the terminal: \(screens)")
    }

    func testATerminalLeftForHomeDoesNotOpenOnLaunch() {
        launchSeededSimulatorTerminal(sessionName: Self.sessionName)
        goHomeThroughMenu()
        XCTAssertTrue(app.buttons["library.add-server"].waitToExist(timeout: 5), "Home didn't come up")
        killInTheBackground()

        relaunchKeepingTheReopen()
        XCTAssertTrue(app.buttons["library.add-server"].waitToExist(timeout: 10), "Home didn't come up")
        XCTAssertFalse(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 3), "a terminal opened anyway")
    }

    func killInTheBackground() {
        XCUIDevice.shared.press(.home)
        let away = NSPredicate { _, _ in self.app.state != .runningForeground }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: away, evaluatedWith: nil)], timeout: 5), .completed,
                       "the app didn't go to the background")
        app.terminate()
    }

    /// The first launch drops what earlier tests left; this one keeps what the first launch remembered.
    func relaunchKeepingTheReopen() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = Self.sessionName
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_REOPEN"] = "keep"
        app.launch()
    }
}
