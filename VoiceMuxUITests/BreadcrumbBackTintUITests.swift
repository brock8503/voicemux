import XCTest

/// Back in the location title's menu tints the part one level up, as a tap on that part would: Panes' Back tints
/// the window, Windows' the session, and Sessions' (Servers) no part.
final class BreadcrumbBackTintUITests: VoiceMuxUITestCase {
    private let parts = [
        "session": "terminal.navigation.title.session",
        "window": "terminal.navigation.title",
        "pane": "terminal.navigation.title.pane"
    ]

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Waits until `tinted` alone of the title's parts reads as selected; nil for none.
    private func assertTinted(_ tinted: String?, _ step: String) {
        for (name, identifier) in parts {
            let part = app.buttons[identifier]
            let selected = NSPredicate(format: "isSelected == %@", NSNumber(value: name == tinted))
            let wait = XCTNSPredicateExpectation(predicate: selected, object: part)
            XCTAssertEqual(
                XCTWaiter().wait(for: [wait], timeout: 3), .completed,
                "\(step): \(name) selected \(part.isSelected), expected \(name == tinted)"
            )
        }
        shoot(step)
    }

    func testBackFromThePaneMenuTintsEachPartOneLevelUp() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"editor","panes":[0,1]},{"id":1,"index":1,"name":"logs","panes":[2]}]"#
        launchSeededSimulatorTerminal()
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitToExist(timeout: 10))
        assertTinted(nil, "tint-0-closed")
        pane.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitToExist(timeout: 3))
        assertTinted("pane", "tint-1-panes")
        let back = app.buttons["terminal.navigation.back"]
        for (step, tinted) in [("tint-2-windows", "window"), ("tint-3-sessions", "session"), ("tint-4-servers", nil)] {
            XCTAssertTrue(back.waitToExist(timeout: 3), "no Back before \(step)")
            back.tap()
            assertTinted(tinted, step)
        }
    }
}
