import XCTest

/// A host typed with its port after a colon ("example.com:2222") is split as the host field is left: the host keeps
/// the name and Port gets the digits, on Add Server and on setup's server step.
final class ServerHostPortUITests: VoiceMuxUITestCase {
    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func typeHostThenLeave(host: String, next: String, typed: String) {
        let field = app.textFields[host]
        XCTAssertTrue(field.waitToExist(timeout: 10), "no \(host)")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "no keyboard")
        field.typeText(typed)
        app.textFields[next].tap()
    }

    func testAddServerMovesAPortTypedAfterTheHostToPort() {
        launchSimulatorApp()
        let add = app.buttons["library.empty.add-server"]
        XCTAssertTrue(add.waitToExist(timeout: 10))
        add.tap()
        typeHostThenLeave(host: "connection.host", next: "connection.username", typed: "example.com:2222")
        let port = app.textFields["connection.port"]
        XCTAssertTrue(port.waitForValue("2222", timeout: 3), "Port reads \(port.value ?? "-")")
        shoot("add-server-after")
        XCTAssertEqual(app.textFields["connection.host"].value as? String, "example.com")
    }

    func testSetupServerStepMovesAPortTypedAfterTheHostToPort() {
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "server"
        launchSimulatorApp()
        XCTAssertTrue(app.descendants(matching: .any)["setup.page.server.connect"].waitToExist(timeout: 10))
        typeHostThenLeave(host: "setup.server.host", next: "setup.server.user", typed: "192.168.1.10:2200")
        let port = app.textFields["setup.server.port"]
        XCTAssertTrue(port.waitForValue("2200", timeout: 3), "Port reads \(port.value ?? "-")")
        shoot("setup-server-after")
        XCTAssertEqual(app.textFields["setup.server.host"].value as? String, "192.168.1.10")
    }
}
