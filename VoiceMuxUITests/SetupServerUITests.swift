import XCTest

/// Setup's step 1, Connect a server, against the simulated server: the live check, tmux missing, a sign-in that
/// fails, skipping it, and its focused wizard from Settings.
final class SetupServerUITests: VoiceMuxUITestCase {
    private var header: XCUIElement { app.staticTexts["setup.header"] }
    private var primary: XCUIElement { app.buttons["setup.primary"] }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func launchAtTheServerStep(_ environment: [String: String] = [:]) {
        app.launchEnvironment.merge(environment) { $1 }
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "server"
        launchSimulatorApp()
        XCTAssertTrue(element("setup.page.server.connect").waitForExistence(timeout: 10))
    }

    private func type(_ text: String, into identifier: String) {
        let field = app.textFields[identifier]
        XCTAssertTrue(field.waitForExistence(timeout: 3), "no \(identifier)")
        field.tap()
        field.typeText(text)
    }

    private func fillAndConnect() {
        type("127.0.0.1", into: "setup.server.host")
        type("demo", into: "setup.server.user")
        XCTAssertEqual(element("setup.server.key").label.contains("· new"), true, "no key: \(element("setup.server.key").label)")
        XCTAssertEqual(primary.label, "Connect")
        primary.tap()
    }

    func testConnectingAServerChecksItAndDoneOpensIt() {
        launchAtTheServerStep()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 1 of 6", timeout: 3))
        fillAndConnect()

        let connected = element("setup.server.check.connected")
        XCTAssertTrue(connected.waitForExistence(timeout: 10), "the check didn't run")
        XCTAssertTrue(connected.label.contains("Connected as demo"), "read \(connected.label)")
        XCTAssertTrue(element("setup.server.check.tmux").label.contains("tmux 3.5a found"))
        XCTAssertTrue(primary.waitForLabel(containing: "Continue", timeout: 3))

        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 2 of 6", timeout: 3))
        app.buttons["setup.secondary"].tap() // Skip voice
        for _ in 0..<3 { app.buttons["setup.skip"].tap() }
        let row = element("setup.done.row.server")
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertEqual(row.value as? String, "done")
        XCTAssertTrue(row.label.contains("127.0.0.1 over SSH"), "read \(row.label)")

        XCTAssertEqual(primary.label, "Open 127.0.0.1")
        primary.tap()
        XCTAssertTrue(element("library.server.detail").waitForExistence(timeout: 10), "Open didn't open the server")
    }

    /// Return walks the fields as on Add Server and, from the last, connects: a hardware keyboard's Return used
    /// to stop in Port with Connect still to tap.
    func testReturnInTheLastFieldConnects() {
        launchAtTheServerStep()
        let host = app.textFields["setup.server.host"]
        XCTAssertTrue(host.waitToExist(timeout: 3))
        host.tap()
        host.typeText("127.0.0.1\n")
        app.typeText("demo\n")
        app.typeText("\n")
        XCTAssertTrue(
            element("setup.server.check.connected").waitToExist(timeout: 10), "Return in Port didn't connect"
        )
    }

    /// Return in Port connects only when Connect would: with no user it leaves the step as it was.
    func testReturnInTheLastFieldWithoutAUserDoesNotConnect() {
        launchAtTheServerStep()
        let host = app.textFields["setup.server.host"]
        XCTAssertTrue(host.waitToExist(timeout: 3))
        host.tap()
        host.typeText("127.0.0.1\n")
        app.typeText("\n")
        app.typeText("\n")
        let connected = element("setup.server.check.connected")
        XCTAssertFalse(connected.waitForExistence(timeout: 3), "it connected with no user")
        XCTAssertEqual(primary.label, "Connect")
        XCTAssertFalse(primary.isEnabled, "Connect is enabled with no user")
    }

    func testTmuxMissingSaysSoAndStillContinues() {
        launchAtTheServerStep(["VOICEMUX_UI_TEST_TMUX_MISSING": "1"])
        fillAndConnect()
        let tmux = element("setup.server.check.tmux")
        XCTAssertTrue(tmux.waitForExistence(timeout: 10))
        XCTAssertTrue(tmux.label.contains("tmux not found"), "read \(tmux.label)")
        XCTAssertTrue(primary.waitForLabel(containing: "Continue", timeout: 3))
        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 2 of 6", timeout: 3))
    }

    func testASignInFailureKeepsTheFieldsAndSaysWhy() {
        launchAtTheServerStep(["VOICEMUX_UI_TEST_SETUP_SERVER_CHECK": "authentication"])
        fillAndConnect()
        let error = element("setup.server.error")
        XCTAssertTrue(error.waitForExistence(timeout: 10), "no error shown")
        XCTAssertTrue(error.label.contains("Check the user and the password or key"), "read \(error.label)")
        XCTAssertEqual(app.textFields["setup.server.host"].value as? String, "127.0.0.1")
        XCTAssertEqual(primary.label, "Connect")
        XCTAssertTrue(primary.isEnabled)
    }

    func testSkippingTheServerStepLeavesNoSetupSheet() {
        launchAtTheServerStep()
        type("127.0.0.1", into: "setup.server.host")
        app.buttons["setup.skip"].tap()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 2 of 6", timeout: 3))
        app.buttons["setup.secondary"].tap() // Skip voice
        for _ in 0..<3 { app.buttons["setup.skip"].tap() }
        primary.tap()
        XCTAssertTrue(element("setup.wizard").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["connection.host"].waitForExistence(timeout: 2), "an Add Server sheet came up")
    }

    func testTheFocusedServerWizardWalksItsThreePages() {
        launchSimulatorApp()
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5))
        let row = element("settings.setup.server")
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "no Set up a server row")
        XCTAssertEqual(row.value as? String, "not set up")
        row.tap()

        XCTAssertTrue(header.waitForLabel(containing: "Server · 1 of 3", timeout: 5))
        XCTAssertTrue(element("setup.page.server.where").exists)
        type("127.0.0.1", into: "setup.server.host")
        type("demo", into: "setup.server.user")
        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "Server · 2 of 3", timeout: 3))
        XCTAssertTrue(element("setup.server.install").exists, "no Install on Server")
        primary.tap()
        XCTAssertTrue(header.waitForLabel(containing: "Server · 3 of 3", timeout: 3))
        XCTAssertEqual(primary.label, "Connect")
        primary.tap()
        XCTAssertTrue(element("setup.server.check.connected").waitForExistence(timeout: 10))
        XCTAssertTrue(primary.waitForLabel(containing: "Continue", timeout: 3))
        primary.tap()
        XCTAssertTrue(element("setup.wizard").waitForNonExistence(timeout: 5))
        XCTAssertTrue(scrollSettings(back: true) { isClearOfSettingsBar(row) })
        XCTAssertEqual(row.value as? String ?? "", "", "the badge stayed after a server was added")
    }
}
