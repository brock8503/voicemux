import XCTest

/// The server's tmux options give the composer a row of items for the app in the focused pane, beside the +: an
/// insert alias puts its text in the draft, and a key goes to the pane.
final class TmuxConfigComposerUITests: VoiceMuxUITestCase {
    private func launchWithTmuxOptions(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = data.map { String(decoding: $0, as: UTF8.self) }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        launchSeededSimulatorTerminal()
    }

    private func item(_ index: Int) -> XCUIElement {
        app.buttons["terminal.composer.item.\(index)"]
    }

    /// What the simulated tmux server has been sent for its panes, control characters escaped (`\e`).
    private var receivedInput: XCUIElement {
        app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
    }

    private func saveScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The simulated pane runs `zsh`, so the composer shows the `zsh` list: the `think` alias, then Escape.
    func testClaudeComposerRowInsertsAndSends() {
        launchWithTmuxOptions([
            "@voicemux-app-format": "#{pane_current_command}",
            "@voicemux-composer-zsh": "@u esc",
            "@voicemux-alias-u": #"label=think insert="ultrathink ""#,
        ])

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 10))
        composerToggle.tap()

        let think = item(0)
        XCTAssertTrue(think.waitForExistence(timeout: 10), "the composer has no row")
        let labelled = expectation(for: NSPredicate(format: "label == %@", "think"), evaluatedWith: think)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the row has no think alias")
        XCTAssertTrue(item(1).exists, "the row has no Escape")
        saveScreenshot(named: "composer-row")

        think.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let filled = expectation(for: NSPredicate(format: "value == %@", "ultrathink "), evaluatedWith: field)
        XCTAssertEqual(XCTWaiter().wait(for: [filled], timeout: 5), .completed, "draft is \(String(describing: field.value))")

        item(1).tap()
        XCTAssertTrue(receivedInput.waitForExistence(timeout: 5), "no received-input probe")
        let sent = expectation(for: NSPredicate(format: "value == %@", #"\e"#), evaluatedWith: receivedInput)
        XCTAssertEqual(
            XCTWaiter().wait(for: [sent], timeout: 5), .completed,
            "tmux received \(String(describing: receivedInput.value))"
        )
        XCTAssertEqual(field.value as? String, "ultrathink ", "a key from the row leaves the draft alone")
    }
}
