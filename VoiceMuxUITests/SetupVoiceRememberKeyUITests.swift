import XCTest

/// The Voice step and a kept API key: Remember this key keeps the key once the tools are added, and a key kept in
/// Settings syncs with nothing typed. ElevenLabs and the key store are the UI-test stand-ins.
final class SetupVoiceRememberKeyUITests: VoiceMuxUITestCase {
    private let agentID = "agent_01jxuitest4k2f"

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func launch(_ environment: [String: String]) {
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_STORE"] = "memory"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "voice"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_VOICE_SYNC"] = "ok"
        app.launchEnvironment.merge(environment) { $1 }
        launchSimulatorApp()
    }

    /// Scrolls the page until `target` sits above the pinned buttons, as SetupVoiceUITests does.
    private func reveal(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        dropKeyboard()
        let page = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'setup.page.voice.'")
        ).firstMatch
        let buttonsTop = app.buttons["setup.primary"].frame.minY - 12
        func clear() -> Bool { target.exists && target.isHittable && target.frame.maxY <= buttonsTop }
        for _ in 0..<12 where !clear() { page.swipeUp(velocity: .slow) }
        XCTAssertTrue(clear(), "can't reach \(target)", file: file, line: line)
    }

    private func dropKeyboard() {
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<2 where keyboard.exists {
            app.typeText("\n")
            _ = keyboard.waitForNonExistence(timeout: 2)
        }
    }

    private func typeAgentID() {
        let field = app.textFields["setup.voice.agentID"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(agentID)
        dropKeyboard()
    }

    private func syncAndApply() {
        let sync = app.buttons["setup.voice.sync"]
        reveal(sync)
        XCTAssertTrue(sync.isEnabled, "the sync waits for a key")
        sync.tap()
        let apply = app.buttons["setup.voice.applySync"]
        _ = apply.waitForExistence(timeout: 3)
        reveal(apply)
        apply.tap()
        XCTAssertTrue(element("setup.voice.syncResult").waitForLabel(containing: "created", timeout: 15))
    }

    func testRememberThisKeyKeepsTheKeyOnceTheToolsAreAdded() {
        launch([:])
        typeAgentID()
        let key = app.secureTextFields["setup.voice.apiKey"]
        reveal(key)
        key.tap()
        key.typeText("sk_ui_test_typed")
        dropKeyboard()
        let remember = app.switches["setup.voice.rememberKey"]
        reveal(remember)
        XCTAssertEqual(remember.value as? String, "0", "Remember this key starts on")
        remember.switches.firstMatch.tap()
        XCTAssertEqual(remember.value as? String, "1")

        syncAndApply()

        XCTAssertTrue(key.waitForValue("Saved on this iPhone", timeout: 5), "the field reads \(key.value ?? "nil")")
        XCTAssertFalse(remember.exists, "Remember this key is still offered with a key kept")
        XCTAssertTrue(app.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH 'Using the key saved on this iPhone'")
        ).firstMatch.exists, "the note doesn't say the kept key is used")
    }

    func testAKeyKeptInSettingsSyncsWithNothingTyped() {
        launch(["VOICEMUX_UI_TEST_ELEVENLABS_KEY": "saved"])
        typeAgentID()
        let key = app.secureTextFields["setup.voice.apiKey"]
        reveal(key)
        XCTAssertTrue(key.waitForValue("Saved on this iPhone", timeout: 5), "the field reads \(key.value ?? "nil")")
        XCTAssertFalse(app.switches["setup.voice.rememberKey"].exists)
        let sync = app.buttons["setup.voice.sync"]
        reveal(sync)
        XCTAssertEqual(sync.label, "Add VoiceMux's Tools")
        syncAndApply()
    }
}
