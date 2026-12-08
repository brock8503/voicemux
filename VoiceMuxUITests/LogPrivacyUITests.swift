import XCTest

/// What a real session puts in Export Logs: typed text, a draft, dictation and the agent's conversation each carry a
/// marker, and none may reach the log ring or the exported file. The app counts the markers it finds in either and
/// reports the count on the Export Logs button.
final class LogPrivacyUITests: AgentUITestCase {
    static let markers = [
        "typed": "hunter2-TYPEDSECRET-7c1f",
        "draft": "DRAFTSECRET-3b9e",
        "dictated": "DICTATEDSECRET-8a2d",
        "agent": "AGENTSECRET-5e4c",
        "token": "ghp_" + String(repeating: "Q", count: 36),
    ]

    func testASessionsTextStaysOutOfTheExportedLogs() {
        runSessionAndExport()
    }

    /// Detailed Logging adds the terminal's and the transport's traces, which see the bytes themselves.
    func testASessionsTextStaysOutOfTheExportedLogsWithDetailedLogging() {
        app.launchArguments += ["-VoiceMuxLog.detailedLoggingUntil", "<date>2099-01-01T00:00:00Z</date>"]
        runSessionAndExport()
    }

    private func runSessionAndExport() {
        app.launchEnvironment["VOICEMUX_UI_TESTING_LOG_MARKERS"] = Self.markers.values.joined(separator: "\n")
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = Self.markers["dictated"]!
        launchWithAgentScript("echo", dockedLaunch: false)
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitForExistence(timeout: 10))

        // Typed into the terminal, as a password would be.
        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText(Self.markers["typed"]! + " " + Self.markers["token"]! + "\n")

        // The agent's conversation.
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        let agentField = app.textViews["agent.composer.field"]
        XCTAssertTrue(agentField.waitForExistence(timeout: 5))
        agentField.tap()
        agentField.typeText(Self.markers["agent"]!)
        app.buttons["agent.composer.send"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let drawer = element("agent.drawer")
        // Down to the dock: on iOS 18 the first drag only drops the composer's keyboard.
        for _ in 0..<2 where drawer.exists {
            drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
            _ = drawer.waitForNonExistence(timeout: 2)
        }

        // A draft, then dictation into it.
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(Self.markers["draft"]!)
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let stop = app.buttons["terminal.composer.dictation.stop"]
        if stop.exists { stop.tap() }

        // Export from Settings, over the terminal.
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let export = app.buttons["settings.export-logs"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(export) }, "Export Logs isn't whole on screen")
        export.tap()
        XCTAssertEqual(export.value as? String, "VoiceMux logs; launch; 0 markers")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
