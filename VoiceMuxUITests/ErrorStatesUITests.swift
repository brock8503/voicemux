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
            XCTAssertTrue(app.buttons["library.empty.add-server"].waitToExist(timeout: 5))
            attach(name: "no-servers", theme: theme)
        }
    }

    /// The server page's Notice title for each failure, in the words the terminal's panel uses (`ErrorCopy`).
    private static let serverPageWords = [
        "unreachable": "Can’t reach the server",
        "authentication": "Sign-in refused",
        "tmuxMissing": "tmux isn’t on the server"
    ]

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
                XCTAssertTrue(app.buttons[action].waitToExist(timeout: 5), "\(failure): no \(action)")
                if let words = Self.serverPageWords[failure] {
                    let line = app.staticTexts.matching(NSPredicate(format: "label == %@", words)).firstMatch
                    XCTAssertTrue(line.exists, "\(failure): the server page doesn't say \(words)")
                }
                attach(name: "server-\(failure)", theme: theme)
            }
        }
    }

    /// A notice's actions are 44 points tall to the touch and to VoiceOver, not just their text's height: the
    /// accessibility audit found Update Credentials too small to hit.
    func testANoticesActionsAreTallEnoughToHit() {
        launchSeeded(failure: "authentication", theme: "dracula")
        openFirstServer()
        let action = app.buttons["library.server.update-credentials"]
        XCTAssertTrue(action.waitToExist(timeout: 5))
        XCTAssertGreaterThanOrEqual(action.frame.height, 44, "Update Credentials is \(action.frame.height) pt tall")
    }

    /// Taller hit areas mustn't reach into a neighbouring action, side by side or stacked at the largest text,
    /// where the 44-point frames abut.
    func testANoticesActionsDoNotOverlap() {
        for size in ["", "UICTContentSizeCategoryAccessibilityXXXL"] {
            app.launchArguments = size.isEmpty ? [] : ["-UIPreferredContentSizeCategoryName", size]
            launchSeeded(failure: "unreachable", theme: "dracula")
            openFirstServer()
            let retry = app.buttons["library.server.retry"], edit = app.buttons["library.server.check-failed.edit"]
            XCTAssertTrue(retry.waitToExist(timeout: 5) && edit.waitToExist(timeout: 5), "no actions at \(size)")
            let overlap = retry.frame.intersection(edit.frame)
            XCTAssertTrue(overlap.isNull || overlap.width * overlap.height == 0, "overlap \(overlap) at \(size)")
            XCTAssertGreaterThanOrEqual(edit.frame.height, 44, "Edit Server at \(size)")
        }
    }

    func testTerminalStates() {
        // By title: the panel's own identifier covers its buttons'.
        let actions = [
            "unreachable": "Try Again",
            "authentication": "Update Credentials",
            "sessionEnded": "Close",
            "tmuxMissing": "Try Again"
        ]
        for (failure, action) in actions.sorted(by: { $0.key < $1.key }) {
            for theme in Self.themes {
                launchSeeded(failure: failure, theme: theme)
                let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
                XCTAssertTrue(session.waitToExist(timeout: 5), "\(failure): no saved session")
                session.tap()
                let panel = app.descendants(matching: .any)["terminal.status.failed"].firstMatch
                XCTAssertTrue(panel.waitToExist(timeout: 10), "\(failure): no repair panel")
                XCTAssertTrue(app.buttons[action].exists, "\(failure): no \(action)")
                attach(name: "terminal-\(failure)", theme: theme)
            }
        }
    }

    /// A pane whose first frame comes later than 2 s, as on a slow or busy device, isn't a disconnection: it stays
    /// "Opening" and shows once the frame comes, with no repair panel, and the log says it was slow. It used to fail
    /// at 2 s with "Something went wrong with this session." though the session was attached.
    func testAFirstFrameLaterThanTwoSecondsShowsThePaneNotTheDisconnectedPanel() throws {
        launchWithFirstFrame(delayMs: 4000)
        XCTAssertTrue(app.descendants(matching: .any)["terminal.input.ready"].waitForExistence(timeout: 15), "the pane never got ready")
        XCTAssertFalse(app.descendants(matching: .any)["terminal.status.failed"].exists, "the late frame showed the repair panel")
        let events = try loggedEvents()
        XCTAssertEqual(events.filter { $0.contains("pane.firstFrameSlow") }.count, 1, "\(events)")
        XCTAssertFalse(events.contains { $0.contains("pane.presentationFailed") }, "\(events)")
    }

    /// A first frame that doesn't come by the fail deadline (shortened here to 3 s) is a broken renderer: the repair
    /// panel shows, and the log says it was the first frame's deadline.
    func testAFirstFramePastItsFailDeadlineShowsTheDisconnectedPanel() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS"] = "3000"
        launchWithFirstFrame(delayMs: 6000)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        XCTAssertTrue(failed.firstMatch.waitToExist(timeout: 10), "no repair panel")
        let shown = failed.allElementsBoundByIndex.map { $0.label }
        XCTAssertTrue(shown.contains("Reconnect to open it again."), "the panel said \(shown)")
        let failure = try XCTUnwrap(try loggedEvents().first { $0.contains("pane.presentationFailed") })
        XCTAssertTrue(failure.contains("cause=first_frame_timeout"), failure)
        XCTAssertTrue(failure.contains("published=false"), failure)
    }

    /// Opens the seeded session with each pane's first frame held back `delayMs` (`VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS`).
    private func launchWithFirstFrame(delayMs: Int) {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS"] = "\(delayMs)"
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5))
        session.tap()
    }

    /// The lines of the `terminal.log.events` probe.
    private func loggedEvents() throws -> [String] {
        let events = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertTrue(events.waitToExist(timeout: 5), "no log events probe")
        return (events.value as? String)?.split(separator: "\n").map(String.init) ?? []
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
        XCTAssertTrue(server.waitToExist(timeout: 5))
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
