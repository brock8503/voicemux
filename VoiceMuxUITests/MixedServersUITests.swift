import XCTest

/// Home with a server that can't be reached beside one that answers: each row says only its own state.
final class MixedServersUITests: VoiceMuxUITestCase {
    func testAnUnreachableServerBesideOneThatAnswers() {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE_HOST"] = "example.com"
        app.launch()
        let addServer = app.buttons["library.add-server"]
        XCTAssertTrue(addServer.waitToExist(timeout: 10))
        addServer.tap()
        let fields = [("connection.name", "Studio"), ("connection.host", "127.0.0.1"), ("connection.username", "demo")]
        for (id, text) in fields {
            let field = app.textFields[id]
            XCTAssertTrue(field.waitToExist(timeout: 3), "no \(id)")
            field.tap()
            field.typeText(text)
        }
        app.secureTextFields["connection.password"].tap()
        app.secureTextFields["connection.password"].typeText("secret")
        app.buttons["connection.save"].tap()
        XCTAssertTrue(app.buttons["connection.save"].waitToDisappear(timeout: 10), "Studio wasn't added")
        if !app.buttons["library.settings"].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }

        let rows = app.descendants(matching: .any).matching(identifier: "library.server.row")
        XCTAssertTrue(rows.element(boundBy: 1).waitToExist(timeout: 10), "Home doesn't list both servers")
        let failing = row(named: "UI Test Server"), answering = row(named: "Studio")
        XCTAssertTrue(failing.exists && answering.exists, "no row for one of the servers")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "home-mixed"
        shot.lifetime = .keepAlways
        add(shot)
        let cantReach = "Can’t Reach"
        XCTAssertTrue(
            failing.staticTexts[cantReach].waitToExist(timeout: 10) || failing.label.contains(cantReach),
            "UI Test Server doesn't say it can't be reached: \(failing.label)"
        )
        XCTAssertFalse(answering.label.contains(cantReach), "Studio says it can't be reached: \(answering.label)")
        XCTAssertFalse(answering.staticTexts[cantReach].exists, "Studio's row says it can't be reached")
    }

    /// The server row that names `name`, in its own label or a text inside it.
    private func row(named name: String) -> XCUIElement {
        let rows = app.descendants(matching: .any).matching(identifier: "library.server.row")
        for index in 0..<rows.count {
            let row = rows.element(boundBy: index)
            if row.label.contains(name) || row.staticTexts[name].exists { return row }
        }
        return rows.element(boundBy: rows.count)
    }
}
