import XCTest

/// Edit Session has no Save: a rename is saved when the form closes, by the X or a pull (the user's call of
/// 2026-12-14). Edit Server's close is an in-app test: EditFormsSaveOnCloseAppTests.
final class EditFormsSaveOnCloseUITests: VoiceMuxUITestCase {
    private var discard: XCUIElement { app.buttons["connection.discard"].firstMatch }

    override func setUp() {
        super.setUp()
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password"
            ],
            uniquingKeysWith: { _, new in new }
        )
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

    private func waitForLabel(of element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }
}
