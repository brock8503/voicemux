import XCTest

/// A draft written in a session the app created is still there after the app is quit and opened again. A draft kept
/// per pane and restored on a new launch are unit tests: ComposerDraftStoreTests.
final class ComposerDraftUITests: VoiceMuxUITestCase {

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
        field.typeTextKeepingFirstKey("draft in a new session")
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
        if !newSession.waitToExist(timeout: 1) {
            let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
            XCTAssertTrue(server.waitToExist(timeout: 3), "no server on Home")
            server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
            XCTAssertTrue(newSession.waitToExist(timeout: 2), "no New Session button")
        }
        newSession.tap()
        let sessionName = app.textFields["connection.session"]
        XCTAssertTrue(sessionName.waitToExist(timeout: 2))
        sessionName.tap()
        sessionName.typeText(name)
        XCTAssertTrue(sessionName.waitForValue(name, timeout: 5), "the name field shows \(String(describing: sessionName.value))")
        app.buttons["connection.save"].tap()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitToExist(timeout: 10))
        waitForLiveTerminalInputReady(timeout: 10)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func openComposer() -> XCUIElement {
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitToExist(timeout: 10))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 5), "the composer didn't open")
        return field
    }
}
