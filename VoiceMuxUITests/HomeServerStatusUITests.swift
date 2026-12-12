import XCTest

/// A server whose sessions couldn't be listed says so on Home's row, without opening its page.
final class HomeServerStatusUITests: AgentUITestCase {
    func testAnUnreachableServerSaysSoOnHome() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment = Self.seededServerEnvironment
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
            app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            app.launch()

            let row = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            let says = NSPredicate(format: "label CONTAINS %@", "Can’t Reach")
            let said = XCTNSPredicateExpectation(predicate: says, object: row)
            XCTAssertEqual(
                XCTWaiter().wait(for: [said], timeout: 8), .completed,
                "Home's row doesn't say the server can't be reached: \(row.label)"
            )
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "home-unreachable-\(theme)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testAServerThatAnswersHasNoStatus() {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launch()
        let row = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        for word in ["Can’t Reach", "Offline", "Sign-in Refused", "Not Checked", "tmux Missing"] {
            XCTAssertFalse(row.label.contains(word), "a healthy server's row says \(word): \(row.label)")
        }
    }
}
