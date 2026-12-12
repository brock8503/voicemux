import XCTest

/// Each page has one commit look, and an action that removes something asks first: a tap outside the question
/// cancels, and nothing goes until its red choice.
final class ControlsButtonsUITests: AgentUITestCase {
    private func reach(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let reached = scrollSettings { isTappableInSettings(control) }
            || scrollSettings(back: true) { isClearOfSettingsBar(control) }
        XCTAssertTrue(reached, "\(control) isn't on screen", file: file, line: line)
    }

    /// Off the dialog, at the top of the screen: on iPhone the question sits at the bottom.
    private func tapOutsideTheQuestion() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
    }

    private func exportSummary() -> String {
        let export = app.buttons["settings.export-logs"]
        reach(export)
        export.tap()
        let summary = export.value as? String ?? ""
        let close = app.buttons["Close"].firstMatch
        if close.waitForExistence(timeout: 2) { close.tap() }
        return summary
    }

    func testClearLogsAsksFirstAndCancelKeepsThem() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launch()
        app.buttons["library.settings"].tap()
        XCTAssertTrue(exportSummary().hasSuffix("; launch"), "this launch isn't in the logs")

        let clear = app.buttons["settings.clear-logs"]
        reach(clear)
        XCTAssertEqual(clear.label, "Clear Logs…")
        clear.tap()
        let confirm = app.buttons["Clear"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Clear Logs didn't ask first")
        tapOutsideTheQuestion()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3), "a tap outside didn't cancel")
        XCTAssertTrue(exportSummary().hasSuffix("; launch"), "cancelling cleared the logs")

        reach(clear)
        clear.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(exportSummary().hasSuffix("; no launch"), "Clear Logs didn't clear them")
    }

    func testRemoveSecretAsksFirst() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let privateAgent = app.switches["agent.settings.private"]
        reach(privateAgent)
        if (privateAgent.value as? String) != "1" {
            privateAgent.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        let endpoint = app.textFields["agent.settings.token-endpoint"]
        reach(endpoint)
        endpoint.tap()
        endpoint.typeText("https://example.com/token\n")
        let secret = app.secureTextFields["agent.settings.app-secret"]
        reach(secret)
        secret.tap()
        secret.typeText("s3cret\n")
        let save = app.buttons["agent.settings.save"]
        reach(save)
        save.tap()

        let remove = app.buttons["agent.settings.remove-secret"]
        reach(remove)
        XCTAssertEqual(remove.label, "Remove Secret…")
        remove.tap()
        let confirm = app.buttons["Remove"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Remove Secret didn't ask first")
        tapOutsideTheQuestion()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3), "a tap outside didn't cancel")
        XCTAssertTrue(remove.exists, "cancelling removed the secret")

        reach(remove)
        remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5), "the secret is still stored")
    }

    func testAgentSaveIsThePagesPrimaryAction() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let save = app.buttons["agent.settings.save"]
        reach(save)
        let width = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(save.frame.width, width * 0.8, "Save isn't the full-width capsule: \(save.frame)")
        XCTAssertEqual(save.label, "Save")
    }
}
