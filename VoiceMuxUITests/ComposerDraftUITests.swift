import XCTest

/// A draft written in the terminal's composer is still there after the app is quit and opened again, for the same
/// server, session and pane of the simulated tmux, whose server and session stay the same across launches.
final class ComposerDraftUITests: VoiceMuxUITestCase {
    func testARelaunchRestoresTheDraft() {
        // The same saved server in both launches, so the draft's key matches.
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_ID"] = "0B7E4C2A-5D19-4F63-8A2E-7C1D9E3B6F48"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        launchSeededSimulatorTerminal()

        let field = openComposer()
        field.tap()
        field.typeText("draft kept across launches")
        // What the field holds, which is what is kept: typing on a busy runner can swap letters.
        let written = (field.value as? String) ?? ""
        XCTAssertFalse(written.isEmpty, "nothing was typed")
        // Past the pause after which a draft is saved.
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        app.terminate()
        // The first launch drops drafts left by earlier tests; this one keeps what the first launch saved.
        app.launchEnvironment["VOICEMUX_UI_TEST_COMPOSER_DRAFTS"] = "keep"
        launchSeededSimulatorTerminal()

        let restored = openComposer()
        let shown = expectation(for: NSPredicate(format: "value == %@", written), evaluatedWith: restored)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed,
                       "the composer shows \(String(describing: restored.value)), not the draft")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "draft-after-relaunch"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A draft written in a session the app created, whose launch couldn't say which tmux server it is on, is back
    /// when the session is opened again after a relaunch.
    func testADraftInASessionTheAppCreatedComesBackOnRelaunch() {
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_ID"] = "0B7E4C2A-5D19-4F63-8A2E-7C1D9E3B6F48"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        launchSeededSimulatorTerminal()
        goHomeThroughMenu()
        createSession("notes")

        let field = openComposer()
        field.tap()
        field.typeText("draft in a new session")
        let written = (field.value as? String) ?? ""
        XCTAssertFalse(written.isEmpty, "nothing was typed")
        attach("draft-in-created-session")
        // Past the pause after which a draft is saved.
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_COMPOSER_DRAFTS"] = "keep"
        launchSeededSimulatorTerminal(sessionName: "notes")

        let restored = openComposer()
        let shown = expectation(for: NSPredicate(format: "value == %@", written), evaluatedWith: restored)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed,
                       "the composer shows \(String(describing: restored.value)), not the draft")
        attach("draft-after-relaunch")
    }

    /// Starts a session called `name` on the seeded server from Home, and waits for its terminal.
    private func createSession(_ name: String) {
        let newSession = app.buttons["library.server.new-session.toolbar"]
        if !newSession.waitForExistence(timeout: 1) {
            let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
            XCTAssertTrue(server.waitForExistence(timeout: 3), "no server on Home")
            server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
            XCTAssertTrue(newSession.waitForExistence(timeout: 2), "no New Session button")
        }
        newSession.tap()
        let sessionName = app.textFields["connection.session"]
        XCTAssertTrue(sessionName.waitForExistence(timeout: 2))
        sessionName.tap()
        sessionName.typeText(name)
        XCTAssertTrue(sessionName.waitForValue(name, timeout: 5), "the name field shows \(String(describing: sessionName.value))")
        app.buttons["connection.save"].tap()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 10))
        waitForLiveTerminalInputReady(timeout: 10)
    }

    /// Each pane keeps its own draft: written in window-0's pane, it isn't in the logs window's, and it is back on
    /// returning to window-0.
    func testADraftStaysWithItsPane() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))

        let field = openComposer()
        field.tap()
        field.typeText("draft for window zero")
        let written = (field.value as? String) ?? ""
        XCTAssertFalse(written.isEmpty, "nothing was typed")

        goToWindow("logs", title: title)
        let other = composerField()
        XCTAssertEqual(other.value as? String ?? "", "", "the draft followed to the logs window's pane")
        attach("draft-in-other-pane")

        goToWindow("window-0", title: title)
        let back = composerField()
        let shown = expectation(for: NSPredicate(format: "value == %@", written), evaluatedWith: back)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed,
                       "the composer shows \(String(describing: back.value)), not window-0's draft")
        attach("draft-back-in-its-pane")
    }

    private func goToWindow(_ name: String, title: XCUIElement) {
        app.buttons["terminal.navigation"].tap()
        let connect = app.buttons["terminal.navigation.window.\(name).connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 3), "no \(name) in the menu")
        connect.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 3))
        let moved = NSPredicate { _, _ in title.label.hasSuffix(name) }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5),
                       .completed, title.label)
    }

    /// The composer's field, opening the composer if a switch closed it.
    private func composerField() -> XCUIElement {
        let field = app.textViews["terminal.composer.field"]
        if field.waitForExistence(timeout: 2) { return field }
        return openComposer()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func openComposer() -> XCUIElement {
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        return field
    }
}
