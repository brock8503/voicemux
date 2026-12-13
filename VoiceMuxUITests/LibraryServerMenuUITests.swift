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
        XCTAssertTrue(server.waitToExist(timeout: 5))

        server.press(forDuration: 1.0)
        let deleteServer = app.buttons["Delete Server"]
        XCTAssertTrue(deleteServer.waitToExist(timeout: 3), "the long press didn't open the server's menu")
        for item in ["New Session", "Resume Latest", "Edit Server"] {
            XCTAssertTrue(app.buttons[item].exists, "the server's menu has no \(item)")
        }

        deleteServer.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitToExist(timeout: 2), "Delete Server should ask first.")
        XCTAssertTrue(server.exists, "The server should stay until the deletion is confirmed.")
        // On iOS 18 the alert fades in over the closing menu, and a tap before it has settled is lost.
        let cancel = alert.buttons["Cancel"]
        XCTAssertTrue(cancel.waitToSettle(), "the alert's Cancel never came to rest")
        for _ in 0..<3 where alert.exists {
            cancel.tap()
            _ = alert.waitForNonExistence(timeout: 2)
        }
        XCTAssertFalse(alert.exists, "Cancel didn't close the alert")
        XCTAssertTrue(server.exists, "Cancelling should keep the server.")
    }
}
