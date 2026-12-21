import XCTest

/// A problem that stays until it is fixed shows as a Notice where it belongs: the server page, the add-server form
/// and the agent's drawer. Each is photographed in a dark and a light theme. The server page's unreachable notice
/// and its largest-text layout are NoticeAppTests, its local network hint NoticeLocalNetworkAppTests, the agent's
/// microphone notice AgentMicrophoneNoticeAppTests.
final class NoticeUITests: AgentUITestCase {
    private static let themes = ["dracula", "voicemuxLight"]

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func attach(_ name: String, theme: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name)-\(theme)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A failed check keeps the form, says why at its top, and goes once a field is edited.
    func testAFailedAddServerShowsANoticeOverTheKeptForm() {
        for theme in Self.themes {
            app.terminate()
            app.launchEnvironment = [
                "VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_THEME": theme,
                "VOICEMUX_UI_TEST_SETUP_SERVER_CHECK": "authentication"
            ]
            app.launch()
            XCTAssertTrue(app.buttons["library.empty.add-server"].waitToExist(timeout: 5))
            app.buttons["library.empty.add-server"].tap()
            let name = app.textFields["connection.name"]
            XCTAssertTrue(name.waitToExist(timeout: 3))
            name.tap()
            name.typeText("Studio")
            let host = app.textFields["connection.host"]
            host.tap()
            host.typeText("127.0.0.1")
            let user = app.textFields["connection.username"]
            user.tap()
            user.typeText("demo")
            let password = app.secureTextFields["connection.password"]
            password.tap()
            password.typeText("secret")
            app.buttons["connection.save"].tap()

            let title = element("connection.notice.title")
            XCTAssertTrue(title.waitToExist(timeout: 10), "no notice")
            XCTAssertEqual(title.label, "Couldn’t add the server")
            XCTAssertTrue(
                element("connection.notice.line").label.contains("Check the user and the password or key"),
                "read \(element("connection.notice.line").label)"
            )
            XCTAssertFalse(app.alerts.firstMatch.exists, "an alert showed too")
            XCTAssertEqual(host.value as? String, "127.0.0.1", "the form wasn't kept")
            attach("add-server-failed", theme: theme)

            host.tap()
            host.typeText("1")
            XCTAssertTrue(title.waitForNonExistence(timeout: 3), "the notice stayed after an edit")
        }
    }
}
