import XCTest

/// A server on the home network that doesn't answer may be one iOS isn't allowed to reach: the terminal's repair panel
/// and the add-server form say to allow Local Network, and the panel opens Settings. A server elsewhere reads as
/// before. The simulator doesn't enforce Local Network, so the failure is forced. Each state's screenshot is attached.
final class LocalNetworkHintUITests: VoiceMuxUITestCase {
    private static let hint = "Allow Local Network for VoiceMux in Settings"
    private static let standard = "UICTContentSizeCategoryL"
    private static let largest = "UICTContentSizeCategoryAccessibilityXXXL"

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    func testTheTerminalPanelForAnUnreachableHomeServerOpensSettings() {
        let cases = [
            ("192.168.1.20", "dracula", Self.standard, "local-dark"),
            ("192.168.1.20", "voicemuxLight", Self.standard, "local-light"),
            ("studio.local", "dracula", Self.largest, "local-ax"),
            ("example.com", "dracula", Self.standard, "public-dark")
        ]
        for (host, theme, size, tag) in cases {
            let isLocal = host != "example.com"
            app.terminate()
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
            app.launchEnvironment = Self.seededServerEnvironment
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = host
            app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            app.launch()
            let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
            XCTAssertTrue(session.waitToExist(timeout: 5), "\(tag): no saved session")
            session.tap()
            let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
            XCTAssertTrue(failed.firstMatch.waitToExist(timeout: 10), "\(tag): no repair panel")
            shoot("localnet-panel-\(tag)")
            let shown = failed.allElementsBoundByIndex.map { $0.label }
            XCTAssertEqual(shown.contains { $0.contains(Self.hint) }, isLocal, "\(tag): the panel said \(shown)")

            // The panel's identifier covers its buttons, so they are found by title.
            let buttons = ["Try Again", "Edit Server", "Open Settings"].map { app.buttons[$0].firstMatch }
            XCTAssertEqual(buttons[2].exists, isLocal, "\(tag): Open Settings")
            for button in buttons.prefix(isLocal ? 3 : 2) where button.exists {
                XCTAssertTrue(button.isHittable, "\(tag): \(button.label) at \(button.frame)")
                XCTAssertTrue(app.frame.contains(button.frame), "\(tag): \(button.label) at \(button.frame)")
            }
            for (index, button) in buttons.enumerated() where button.exists {
                for other in buttons.dropFirst(index + 1) where other.exists {
                    let overlap = button.frame.intersection(other.frame)
                    XCTAssertTrue(overlap.isNull || overlap.width * overlap.height == 0, "\(tag): overlap \(overlap)")
                }
            }
        }
    }

    func testAddingAnUnreachableHomeServerSaysToAllowLocalNetwork() {
        for (host, tag) in [("192.168.1.20", "local"), ("example.com", "public")] {
            app.terminate()
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", Self.standard]
            app.launchEnvironment = [
                "VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_THEME": "dracula",
                "VOICEMUX_UI_TEST_SETUP_SERVER_CHECK": "unreachable"
            ]
            app.launch()
            XCTAssertTrue(app.buttons["library.empty.add-server"].waitToExist(timeout: 5))
            app.buttons["library.empty.add-server"].tap()
            let name = app.textFields["connection.name"]
            XCTAssertTrue(name.waitToExist(timeout: 3))
            name.tap()
            name.typeText("Studio")
            let hostField = app.textFields["connection.host"]
            hostField.tap()
            hostField.typeText(host)
            let user = app.textFields["connection.username"]
            user.tap()
            user.typeText("demo")
            let password = app.secureTextFields["connection.password"]
            password.tap()
            password.typeText("secret")
            app.buttons["connection.save"].tap()

            let line = app.descendants(matching: .any)["connection.notice.line"].firstMatch
            XCTAssertTrue(line.waitToExist(timeout: 10), "\(tag): no notice")
            XCTAssertEqual(line.label.contains(Self.hint), tag == "local", "\(tag): read \(line.label)")
            shoot("localnet-add-\(tag)")
        }
    }

    private func shoot(_ name: String) {
        // Let the state's appearance settle before it is taken.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
