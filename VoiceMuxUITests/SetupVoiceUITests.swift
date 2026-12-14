import XCTest

/// Step 2, Voice, with its UI-test fakes: the clipboard (`VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD`), ElevenLabs
/// (`_SYNC`) and the test call (`_CALL`). The agent is kept in memory (`VOICEMUX_UI_TEST_AGENT_STORE=memory`), so a
/// saved ID never reaches the keychain, where other tests expect none.
final class SetupVoiceUITests: VoiceMuxUITestCase {
    private let agentID = "agent_01jxuitest4k2f"
    private var header: XCUIElement { app.staticTexts["setup.header"] }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    // `continuePastKeyboardTutorial()` isn't used here: it taps any "Continue", and the wizard's primary button is one.

    private func launch(_ environment: [String: String]) {
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_STORE"] = "memory"
        app.launchEnvironment.merge(environment) { $1 }
        launchSimulatorApp()
    }

    /// Leaves for the home screen and comes back, as from ElevenLabs.
    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackgroundSuspended, timeout: 5) || app.state == .runningBackground)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
    }

    /// Scrolls the wizard's page until `target` sits above the pinned buttons. The page scrolls under them, and an
    /// element there still counts as hittable, so a tap on it would land on Continue.
    private func reveal(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        dropKeyboard()
        let page = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'setup.page.voice.'")
        ).firstMatch
        let buttonsTop = app.buttons["setup.primary"].frame.minY - 12
        func clear() -> Bool { target.exists && target.isHittable && target.frame.maxY <= buttonsTop }
        // Above the page's top (a swipe went past it, or a row grew above it): back down, not further up.
        func above() -> Bool { target.exists && target.frame.minY < page.frame.minY }
        for _ in 0..<12 where !clear() {
            if above() { page.swipeDown(velocity: .slow) } else { page.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(clear(), "can't reach \(target)", file: file, line: line)
    }

    private func assertRow(_ number: Int, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = element("setup.voice.row.\(number)")
        let read = row.waitForValue(value, timeout: 5)
        XCTAssertTrue(read, "row \(number) read \(row.value ?? "nil")", file: file, line: line)
    }

    private func typeKey() {
        let field = app.secureTextFields["setup.voice.apiKey"]
        reveal(field)
        field.tap()
        field.typeText("sk_ui_test_key")
        dropKeyboard()
    }

    /// Return ends the edit: the keyboard covers the page's lower half and takes the swipes meant for it.
    private func dropKeyboard() {
        let keyboard = app.keyboards.firstMatch
        // Return in the Agent ID field moves on to the key field; Return there ends the edit.
        for _ in 0..<2 where keyboard.exists {
            app.typeText("\n")
            _ = keyboard.waitForNonExistence(timeout: 2)
        }
    }

    func testTheChecklistTakesAnIDSyncsCallsAndContinues() {
        launch([
            "VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": agentID,
            "VOICEMUX_UI_TEST_SETUP_VOICE_SYNC": "ok", "VOICEMUX_UI_TEST_SETUP_VOICE_CALL": "ok",
        ])
        XCTAssertTrue(element("setup.page.voice.checklist").waitToExist(timeout: 10))
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 2 of 6", timeout: 3))
        assertRow(3, "todo")
        XCTAssertFalse(app.buttons["setup.primary"].isEnabled, "Continue without an ID")

        leaveAndReturn()
        XCTAssertTrue(app.textFields["setup.voice.agentID"].waitForValue(agentID, timeout: 5))
        assertRow(1, "done")
        assertRow(3, "done")

        typeKey()
        let sync = app.buttons["setup.voice.sync"]
        reveal(sync)
        sync.tap()
        // The plan comes in below the page's bottom edge, where the Form makes no rows until it is scrolled to.
        let apply = app.buttons["setup.voice.applySync"]
        _ = apply.waitToExist(timeout: 2)
        reveal(apply)
        let named = element("setup.voice.syncPlan").label
        XCTAssertEqual(named, "For the agent “VoiceMux”:", "the plan doesn't name the agent")
        assertRow(4, "todo")
        let summary = element("setup.voice.syncPlan.summary").label
        XCTAssertTrue(summary.hasPrefix("Adds"), "the plan has no count")
        XCTAssertTrue(summary.hasSuffix("so your words show as you speak."), "no live transcripts: \(summary)")
        let line = element("setup.voice.syncPlan.line")
        XCTAssertFalse(line.exists, "the plan lists its tools before Show Tools")
        // By its title: an identifier on the disclosure would pass to the lines inside it.
        let showTools = app.buttons["Show Tools"]
        reveal(showTools)
        showTools.tap()
        // The lines come in with the disclosure's animation; looked for before it ends, they aren't hittable yet.
        XCTAssertTrue(line.waitToExist(timeout: 3), "Show Tools showed no lines")
        reveal(line)
        XCTAssertTrue(line.label.hasPrefix("Create"), "the plan doesn't list what it creates: \(line.label)")
        reveal(apply)
        apply.tap()
        XCTAssertTrue(element("setup.voice.syncResult").waitForLabel(containing: "created", timeout: 15))
        assertRow(4, "done")

        let call = app.buttons["setup.voice.call"]
        reveal(call)
        call.tap()
        XCTAssertTrue(element("setup.voice.callStatus").waitForLabel(containing: "Heard", timeout: 5))
        assertRow(5, "done")
        app.buttons["setup.voice.hangUp"].tap()

        XCTAssertTrue(app.buttons["setup.primary"].isEnabled)
        app.buttons["setup.primary"].tap()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 3 of 6", timeout: 5), "read \(header.label)")
    }

    func testSkipVoiceMovesOnAndDoneListsItSkipped() {
        launch(["VOICEMUX_UI_TEST_SETUP_START": "voice"])
        XCTAssertTrue(element("setup.page.voice.checklist").waitToExist(timeout: 10))
        XCTAssertEqual(app.buttons["setup.secondary"].label, "Skip voice")
        app.buttons["setup.secondary"].tap()
        XCTAssertTrue(header.waitForLabel(containing: "Setup · 3 of 6", timeout: 5))
        for _ in 0..<3 { app.buttons["setup.skip"].tap() }

        let voice = element("setup.done.row.voice")
        XCTAssertTrue(voice.waitToExist(timeout: 5))
        XCTAssertEqual(voice.value as? String, "skipped")
    }

    /// From Settings: three pages, the ID taken on return, a call, and Settings showing the saved ID after.
    func testTheFocusedWizardPastesTheIDOnReturnAndEndsWithATestCall() {
        launch(["VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": agentID, "VOICEMUX_UI_TEST_SETUP_VOICE_CALL": "ok"])
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5))
        let row = element("settings.setup.voice")
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "no Set up voice row")
        XCTAssertEqual(row.value as? String, "not set up")
        row.tap()

        XCTAssertTrue(header.waitForLabel(containing: "Voice · 1 of 3", timeout: 5), "read \(header.label)")
        XCTAssertTrue(element("setup.page.voice.agent").exists)
        app.buttons["setup.primary"].tap()
        XCTAssertTrue(header.waitForLabel(containing: "Voice · 2 of 3", timeout: 3))
        XCTAssertFalse(app.buttons["setup.primary"].isEnabled, "Next without an ID")

        leaveAndReturn()
        XCTAssertTrue(element("setup.voice.agentID.note").waitToExist(timeout: 5), "no Agent ID note")
        XCTAssertEqual(app.textFields["setup.voice.agentID"].value as? String, agentID)
        app.buttons["setup.primary"].tap()

        XCTAssertTrue(header.waitForLabel(containing: "Voice · 3 of 3", timeout: 5))
        XCTAssertTrue(element("setup.voice.fullControl").label.contains("Full control is off"))
        app.buttons["setup.voice.call"].tap()
        XCTAssertTrue(element("setup.voice.callStatus").waitForLabel(containing: "Heard", timeout: 5))
        app.buttons["setup.primary"].tap()

        XCTAssertTrue(element("setup.wizard").waitForNonExistence(timeout: 5), "the wizard stayed up")
        XCTAssertTrue(settingsForm.exists, "Settings isn't back")
        XCTAssertTrue(row.waitForValue("", timeout: 3), "the row still reads \(row.value ?? "nil")")
        let field = app.textFields["agent.settings.agent-id"]
        XCTAssertTrue(scrollSettings { field.exists && field.isHittable }, "no Agent ID field")
        XCTAssertEqual(field.value as? String, agentID, "Settings shows an old ID")
    }

    func testAFailedSyncSaysWhyAndForgetsTheKey() {
        launch(["VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_SYNC": "failed"])
        let field = app.textFields["setup.voice.agentID"]
        XCTAssertTrue(field.waitToExist(timeout: 10))
        field.tap()
        // Return in the ID field moves on to the API key field.
        field.typeText(agentID + "\n")
        let keyField = app.secureTextFields["setup.voice.apiKey"]
        XCTAssertTrue(keyField.waitToExist(timeout: 3))
        keyField.typeText("sk_ui_test_key")
        dropKeyboard()
        let sync = app.buttons["setup.voice.sync"]
        reveal(sync)
        sync.tap()

        let result = element("setup.voice.syncResult")
        let refused = result.waitForLabel(containing: "ElevenLabs refused the API key", timeout: 5)
        XCTAssertTrue(refused, "read \(result.label)")
        XCTAssertFalse(app.buttons["setup.voice.applySync"].exists, "a failed read offered Apply")
        let key = app.secureTextFields["setup.voice.apiKey"]
        XCTAssertTrue(key.waitForValue("API key", timeout: 3), "the key field kept \(key.value ?? "nil")")
        assertRow(4, "todo")
    }

    func testANonIDOnTheClipboardIsIgnored() {
        launch(["VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": "hello"])
        let field = app.textFields["setup.voice.agentID"]
        XCTAssertTrue(field.waitToExist(timeout: 10))
        leaveAndReturn()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertNotEqual(field.value as? String, "hello")
        assertRow(3, "todo")
        XCTAssertFalse(app.buttons["setup.primary"].isEnabled)
    }

    /// The Private agent switch and its fields start folded away under a row of their own, and the row unfolds them.
    func testPrivateAgentStartsFoldedAway() {
        launch(["VOICEMUX_UI_TEST_SETUP_START": "voice"])
        XCTAssertTrue(element("setup.page.voice.checklist").waitToExist(timeout: 10))
        let fold = app.buttons["setup.voice.private.more"]
        reveal(fold)
        XCTAssertEqual(fold.value as? String, "Hidden")
        XCTAssertFalse(app.switches["setup.voice.private"].exists, "the Private agent switch shows before unfolding")
        fold.tap()
        XCTAssertTrue(fold.waitForValue("Shown", timeout: 3))
        XCTAssertTrue(app.switches["setup.voice.private"].waitToExist(timeout: 3))
        XCTAssertFalse(app.textFields["setup.voice.tokenEndpoint"].exists, "the endpoint shows with the switch off")
    }
}
