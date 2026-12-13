import XCTest

/// A problem that stays until it is fixed shows as a Notice where it belongs: the server page, the add-server form
/// and the agent's drawer. Each is photographed in a dark and a light theme.
final class NoticeUITests: AgentUITestCase {
    private static let themes = ["dracula", "voicemuxLight"]

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func openFirstServer() {
        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitToExist(timeout: 5))
        if !server.isHittable { app.swipeUp() }
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
    }

    private func attach(_ name: String, theme: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name)-\(theme)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAnUnreachableServerShowsANoticeWithTryAgainAndEditServer() {
        for theme in Self.themes {
            app.terminate()
            app.launchEnvironment = Self.seededServerEnvironment
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            app.launch()
            openFirstServer()

            let retry = app.buttons["library.server.retry"]
            XCTAssertTrue(retry.waitToExist(timeout: 5), "no Try Again")
            XCTAssertEqual(retry.label, "Try Again")
            XCTAssertEqual(app.buttons["library.server.check-failed.edit"].label, "Edit Server")
            XCTAssertEqual(element("library.server.check-failed.title").label, "Can’t reach the server")
            attach("server-unreachable", theme: theme)

            app.buttons["library.server.check-failed.edit"].tap()
            XCTAssertTrue(app.textFields["connection.host"].waitToExist(timeout: 5), "Edit Server didn't open")
        }
    }

    /// A server on the local network that doesn't answer may be blocked by a refused Local Network permission:
    /// the notice says so and opens Settings, in place of Edit Server. A server elsewhere isn't told that.
    func testAnUnreachableLocalServerPointsAtLocalNetworkInSettings() {
        let cases = [("192.168.1.20", "dracula"), ("192.168.1.20", "voicemuxLight"), ("example.com", "dracula")]
        for (host, theme) in cases {
            let isLocal = host != "example.com"
            app.terminate()
            app.launchEnvironment = Self.seededServerEnvironment
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = host
            app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            app.launch()
            openFirstServer()
            XCTAssertTrue(app.buttons["library.server.retry"].waitToExist(timeout: 5), "no notice for \(host)")
            let line = element("library.server.check-failed.line").label
            XCTAssertEqual(line.contains("Allow Local Network for VoiceMux in Settings"), isLocal, "\(host): \(line)")
            let settings = app.buttons["library.server.check-failed.settings"]
            XCTAssertEqual(settings.exists, isLocal, "Open Settings, \(host)")
            XCTAssertEqual(app.buttons["library.server.check-failed.edit"].exists, !isLocal, "Edit Server, \(host)")
            if isLocal { attach("server-unreachable-local", theme: theme) }
        }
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

    /// Dismissed, the microphone notice stays gone for that launch, and comes back on the next denial.
    func testADismissedMicrophoneNoticeStaysGone() {
        for theme in Self.themes {
            app.terminate()
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_MIC_PERMISSION"] = "denied"
            launchWithAgentScript("live-on-start")
            startVoiceFromDock()

            let title = app.staticTexts["agent.audio.banner.title"]
            XCTAssertTrue(title.waitToExist(timeout: 5), "no microphone notice")
            XCTAssertEqual(title.label, "VoiceMux can’t use the microphone")
            XCTAssertTrue(app.buttons["agent.audio.banner.settings"].exists)
            attach("microphone-denied", theme: theme)

            app.buttons["agent.audio.banner.dismiss"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 3), "the notice didn't go")
            Thread.sleep(forTimeInterval: 1)
            XCTAssertFalse(title.exists, "the notice came back")
        }
    }

    /// At the largest text size the actions sit one under the other, each whole and clear of the line.
    func testANoticeWrapsItsActionsAtAX5() {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        openFirstServer()

        let retry = app.buttons["library.server.retry"]
        let edit = app.buttons["library.server.check-failed.edit"]
        XCTAssertTrue(retry.waitToExist(timeout: 5))
        let line = element("library.server.check-failed.line")
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(retry.isHittable, "Try Again is covered")
        XCTAssertTrue(edit.isHittable, "Edit Server is covered")
        XCTAssertFalse(retry.frame.intersects(edit.frame), "the actions overlap")
        XCTAssertFalse(retry.frame.intersects(line.frame), "Try Again overlaps the line")
        XCTAssertGreaterThan(edit.frame.minY, retry.frame.minY, "the actions didn't stack")
        attach("server-unreachable-ax5", theme: "default")
    }
}
