import XCTest

/// Home's server row context menu: a long press offers a new session, the latest session to resume, editing and
/// deleting the server, and Delete Server asks first, as the swipe's Delete does.
final class LibraryServerMenuUITests: VoiceMuxUITestCase {
    func testServerRowLongPressOffersItsActionsAndDeleteAsksFirst() {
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
        app.launch()

        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))

        server.press(forDuration: 1.0)
        let deleteServer = app.buttons["Delete Server"]
        XCTAssertTrue(deleteServer.waitForExistence(timeout: 3), "the long press didn't open the server's menu")
        for item in ["New Session", "Resume Latest", "Edit Server"] {
            XCTAssertTrue(app.buttons[item].exists, "the server's menu has no \(item)")
        }

        deleteServer.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 2), "Delete Server should ask first.")
        XCTAssertTrue(server.exists, "The server should stay until the deletion is confirmed.")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 2))
        XCTAssertTrue(server.exists, "Cancelling should keep the server.")
    }
}
