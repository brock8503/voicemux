import XCTest

/// Edit Server and Edit Session have no Save: what was changed is saved when the form closes, by the X or a pull,
/// and a change that can't be saved asks first (the user's call of 2026-12-14).
final class EditFormsSaveOnCloseUITests: VoiceMuxUITestCase {
    private var discard: XCUIElement { app.buttons["connection.discard"].firstMatch }
    private var keepEditing: XCUIElement { app.buttons["connection.keep-editing"].firstMatch }
    private var serverRow: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
    }

    override func setUp() {
        super.setUp()
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
    }

    func testEditServerSavesItsChangeWhenClosed() {
        app.launch()
        let name = openEditServer()
        XCTAssertFalse(app.buttons["connection.save"].exists, "Edit Server still has a Save.")
        name.tap()
        name.typeText(" Two")
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10), "Edit Server didn't close.")
        XCTAssertFalse(discard.exists, "Edit Server asked before saving a valid change.")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(
            waitForLabel(of: serverRow, containing: "Two"),
            "The server's new name wasn't saved: \(serverRow.label)"
        )
    }

    func testEditServerAsksBeforeClosingOverAPortItCantSave() {
        app.launch()
        _ = openEditServer()
        let port = app.textFields["connection.port"]
        port.tap()
        port.typeText("99999")
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(keepEditing.waitToExist(timeout: 3), "Closing over a bad port didn't ask.")
        keepEditing.tap()
        XCTAssertTrue(port.waitToExist(timeout: 2), "Keep Editing closed the form.")
        XCTAssertEqual(port.value as? String, "99999", "Keep Editing lost the typed port.")

        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(discard.waitToExist(timeout: 3), "Closing again didn't ask.")
        discard.tap()
        XCTAssertTrue(port.waitForNonExistence(timeout: 5), "Discard didn't close the form.")
        _ = openEditServer()
        XCTAssertNotEqual(port.value as? String, "99999", "The bad port was saved.")
    }

    func testEditSessionSavesARenameWhenPulledDown() {
        let (session, name) = renameTheSeededSession()
        let bar = app.navigationBars["Edit Session"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
            withVelocity: XCUIGestureVelocity(900),
            thenHoldForDuration: 0
        )
        XCTAssertTrue(name.waitForNonExistence(timeout: 10), "Edit Session didn't close.")
        XCTAssertFalse(discard.exists, "Edit Session asked before saving.")
        XCTAssertTrue(
            waitForLabel(of: session, containing: "-renamed"),
            "The session's new name wasn't saved: \(session.label)"
        )
    }

    func testEditSessionSavesARenameWhenClosedWithTheX() {
        let (session, name) = renameTheSeededSession()
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10), "Edit Session didn't close.")
        XCTAssertFalse(discard.exists, "Edit Session asked before saving.")
        XCTAssertTrue(
            waitForLabel(of: session, containing: "-renamed"),
            "The session's new name wasn't saved: \(session.label)"
        )
    }

    /// Opens Edit Session on the seeded session and types onto its name. Home lists a saved session only while its
    /// server does, so the simulated server lists the new name too.
    private func renameTheSeededSession() -> (session: XCUIElement, name: XCUIElement) {
        app.launchEnvironment["VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS"] = "base-renamed"
        app.launch()
        let session = app.descendants(matching: .any).matching(identifier: "library.session.resume").firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5))
        session.swipeLeft()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 2), "The session row offered no Edit.")
        edit.tap()
        let name = app.textFields["connection.session"]
        XCTAssertTrue(name.waitToExist(timeout: 5))
        XCTAssertFalse(app.buttons["connection.save"].exists, "Edit Session still has a Save.")
        name.tap()
        name.typeText("-renamed")
        return (session, name)
    }

    /// Opens Edit Server from the seeded server's page, going to the page first when Home shows, and returns its name
    /// field. The page's Edit, not the row's menu: on iOS 18 in the simulator, a form opened from a menu got no
    /// keyboard.
    private func openEditServer() -> XCUIElement {
        let edit = app.buttons["library.server.edit"]
        if !edit.exists {
            XCTAssertTrue(serverRow.waitToExist(timeout: 5))
            serverRow.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
        }
        XCTAssertTrue(edit.waitToExist(timeout: 5), "The server's page has no Edit.")
        edit.tap()
        let name = app.textFields["connection.name"]
        XCTAssertTrue(name.waitToExist(timeout: 5), "Edit Server didn't open.")
        return name
    }

    private func waitForLabel(of element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }
}
