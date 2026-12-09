import XCTest

/// Each empty and error state says what is wrong in a line, with a glyph and the one action that fixes it, in a
/// dark and a light theme. Every state's screenshot is attached, named for the state and the theme.
final class ErrorStatesUITests: VoiceMuxUITestCase {
    private static let themes = ["dracula", "voicemuxLight"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Every state is checked and photographed even when one before it fails.
        continueAfterFailure = true
    }

    func testNoServers() {
        for theme in Self.themes {
            app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_THEME": theme]
            app.launch()
            XCTAssertTrue(app.buttons["library.empty.add-server"].waitForExistence(timeout: 5))
            attach(name: "no-servers", theme: theme)
        }
    }

    func testServerPageStates() {
        let actions = [
            "unreachable": "library.server.retry",
            "authentication": "library.server.update-credentials",
            "noSessions": "library.server.new-session.empty",
            "tmuxMissing": "library.server.set-paths",
        ]
        for (failure, action) in actions.sorted(by: { $0.key < $1.key }) {
            for theme in Self.themes {
                launchSeeded(failure: failure, theme: theme)
                openFirstServer()
                XCTAssertTrue(
                    app.descendants(matching: .any)["library.server.state"].waitForExistence(timeout: 5),
                    "\(failure): the server page shows no state"
                )
                XCTAssertTrue(app.buttons[action].exists, "\(failure): no \(action)")
                attach(name: "server-\(failure)", theme: theme)
            }
        }
    }

    func testTerminalStates() {
        // By title: the panel's own identifier covers its buttons'.
        let actions = [
            "unreachable": "Retry",
            "authentication": "Update Credentials",
            "sessionEnded": "Close",
            "tmuxMissing": "Retry",
        ]
        for (failure, action) in actions.sorted(by: { $0.key < $1.key }) {
            for theme in Self.themes {
                launchSeeded(failure: failure, theme: theme)
                let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
                XCTAssertTrue(session.waitForExistence(timeout: 5), "\(failure): no saved session")
                session.tap()
                let panel = app.descendants(matching: .any)["terminal.status.failed"].firstMatch
                XCTAssertTrue(panel.waitForExistence(timeout: 10), "\(failure): no repair panel")
                XCTAssertTrue(app.buttons[action].exists, "\(failure): no \(action)")
                attach(name: "terminal-\(failure)", theme: theme)
            }
        }
    }

    /// A pane whose first frame comes later than the renderer's 2 s deadline, as on a slow or busy device, fails as
    /// a disconnection: the repair panel says "Something went wrong with this session." though the session is
    /// attached, and the log says it was the first frame's deadline. This is the launch failure busy simulators see.
    func testAFirstFrameLaterThanItsDeadlineShowsTheDisconnectedPanel() throws {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS"] = "4000"
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        session.tap()

        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        XCTAssertTrue(failed.firstMatch.waitForExistence(timeout: 10), "no repair panel")
        let shown = failed.allElementsBoundByIndex.map { $0.label }
        XCTAssertTrue(shown.contains("Something went wrong with this session."), "the panel said \(shown)")
        let events = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(events.waitForExistence(timeout: 5), "no log events probe")
        let failure = try XCTUnwrap((events.value as? String)?.split(separator: "\n").first { $0.contains("pane.presentationFailed") })
        XCTAssertTrue(failure.contains("cause=first_frame_timeout"), String(failure))
        XCTAssertTrue(failure.contains("published=false"), String(failure))
    }

    private func launchSeeded(failure: String, theme: String) {
        app.terminate()
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
        if failure == "tmuxMissing" {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_MISSING"] = "1"
        } else {
            app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = failure
        }
        app.launch()
    }

    private func openFirstServer() {
        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        if !server.isHittable { app.swipeUp() }
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
    }

    private func attach(name: String, theme: String) {
        // Let a state's appearance settle before it is taken.
        _ = app.wait(for: .runningForeground, timeout: 1)
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name)-\(theme)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
