import XCTest

/// A saved server's form shows the test builds' "Share debug info with this server" switch, off at first, and keeps
/// it on once turned on.
final class DebugShareSwitchUITests: VoiceMuxUITestCase {
    func testSwitchShowsAndPersists() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()

        let toggle = openServerForm()
        XCTAssertEqual(toggle.label, "Share debug info with this server")
        XCTAssertEqual(toggle.value as? String, "0", "the switch should start off")
        let footer = app.staticTexts[
            "Sends this app's log and, when asked, a screenshot to this server for debugging. Only in test builds."
        ]
        // The form's rows are lazy: the footer is in the tree only once it is on screen.
        for _ in 0..<3 where !footer.isHittable { app.swipeUp() }
        XCTAssertTrue(footer.waitToExist(timeout: 2), "no footer under the switch")
        XCTAssertTrue(toggle.isHittable, "scrolling to the footer hid the switch")
        let still = XCTAttachment(screenshot: app.screenshot())
        still.name = "debug-share-switch-off"
        still.lifetime = .keepAlways
        add(still)

        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        let switchedOn = XCTAttachment(screenshot: app.screenshot())
        switchedOn.name = "debug-share-switch-on"
        switchedOn.lifetime = .keepAlways
        add(switchedOn)
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 10), "the server didn't save")

        let reopened = openServerForm()
        XCTAssertEqual(reopened.value as? String, "1", "the switch didn't stay on")
    }

    /// Opens the seeded server's form, from Home or from the server's page a saved form returns to, and scrolls to
    /// the switch.
    private func openServerForm(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let edit = app.buttons["library.server.edit"]
        if !edit.waitToExist(timeout: 2) {
            let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
            XCTAssertTrue(server.waitToExist(timeout: 15), "no server on Home", file: file, line: line)
            for _ in 0..<3 where !server.isHittable { app.swipeUp() }
            server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
        }
        XCTAssertTrue(edit.waitToExist(timeout: 5), "no Edit on the server", file: file, line: line)
        edit.tap()

        let toggle = app.switches["server.sharesDebugInfo"]
        _ = toggle.waitToExist(timeout: 3)
        for _ in 0..<5 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitToExist(timeout: 3), "no debug info switch", file: file, line: line)
        return toggle
    }
}
