import XCTest

final class AgentUITests: AgentUITestCase {
    func testHarnessLaunchesScriptedAgent() {
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].exists)
        XCTAssertEqual(transportLog(), [])
    }

    func testLaunchButtonStartsScriptedConversation() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 3))
        let probe = app.descendants(matching: .any)["agent.debug.transport"].firstMatch
        let started = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "start(text)"),
            object: probe
        )
        XCTAssertEqual(XCTWaiter().wait(for: [started], timeout: 5), .completed, "transport log: \(transportLog())")
    }

    /// The call goes through the real router to the recording app control, which answers it from a canned
    /// reply (the simulated server never answers tmux's capture) after holding it long enough to be seen.
    func testDockShowsToolCaptionThenAnswer() {
        launchWithAgentScript(
            "read-pane-on-start",
            recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "Test Case DrainTests failed", "truncated": false]],
            controlReplyDelayMs: 4000
        )
        app.buttons["agent.launch"].tap()
        let caption = app.staticTexts["agent.dock.caption"]
        let line = app.staticTexts["agent.dock.line"]
        XCTAssertTrue(caption.waitForLabel(containing: "read_pane · running", timeout: 3))
        XCTAssertTrue(line.waitForLabel(containing: "Working", timeout: 2))
        XCTAssertTrue(waitForRecordedControlCall(prefix: "readPane(", timeout: 3), "calls: \(recordedControlCalls())")

        XCTAssertTrue(line.waitForLabel(containing: "DrainTests", timeout: 5))
        XCTAssertTrue(caption.waitForLabel(containing: "read_pane · lines: 40", timeout: 2), "caption: \(caption.label)")
    }

    func testDraggedLaunchButtonSnapsLeftAndStaysThereAfterRelaunch() {
        launchWithAgentScript("live-on-start")
        let launch = app.buttons["agent.launch"]
        XCTAssertTrue(launch.waitForExistence(timeout: 3))
        let width = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(launch.frame.midX, width / 2, "starts top trailing")

        let start = launch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)))
        let snappedLeft = NSPredicate { _, _ in launch.frame.midX < width / 4 }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: snappedLeft, object: nil)], timeout: 3),
            .completed,
            "launch button at \(launch.frame)"
        )
        let droppedY = launch.frame.midY

        app.terminate()
        app.launchEnvironment["REMUX_UI_TEST_KEEP_LAUNCH_POSITION"] = "1"
        launchSeededSimulatorTerminal()
        XCTAssertTrue(launch.waitForExistence(timeout: 5))
        XCTAssertLessThan(launch.frame.midX, width / 4, "launch button at \(launch.frame)")
        XCTAssertEqual(launch.frame.midY, droppedY, accuracy: 2)

        // A tap still launches.
        launch.tap()
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 3))
    }

    func testDockHidesTheFloatingLaunchButtonWhileLive() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agent.launch"].waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.buttons["agent.mic"].exists)
    }

    func testDockStaysAboveKeyboardToolbar() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        let toolbarKey = app.buttons["terminal.toolbar-key.0"]
        let terminal = app.otherElements["terminal.screen"]

        terminal.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // With the simulator's hardware keyboard connected, the software keyboard stays off screen; the dock
        // must still sit above the toolbar keys, and above the software keyboard whenever that is up.
        let softwareKeyboardOnScreen = keyboard.frame.height > 100 && keyboard.frame.intersects(app.frame)
        if softwareKeyboardOnScreen {
            let settled = NSPredicate { _, _ in toolbarKey.frame.maxY <= keyboard.frame.minY + 1 }
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5),
                .completed,
                "toolbar \(toolbarKey.frame) keyboard \(keyboard.frame)"
            )
            XCTAssertLessThanOrEqual(dock.frame.maxY, keyboard.frame.minY)
        } else {
            XCTContext.runActivity(named: "Software keyboard off screen (hardware keyboard connected)") { _ in }
        }
        XCTAssertTrue(dock.isHittable)
        XCTAssertLessThanOrEqual(dock.frame.maxY, toolbarKey.frame.minY, "dock \(dock.frame) toolbar \(toolbarKey.frame)")
        XCTAssertGreaterThanOrEqual(dock.frame.minY, terminal.frame.minY)
        XCTAssertLessThanOrEqual(terminal.frame.maxY, dock.frame.minY + 1, "the terminal ends where the dock begins")
    }

    /// The simulated server has one session, so leaving for Home and coming back stands in for a switch:
    /// either way the terminal screen goes away and another one comes in front.
    func testDockPersistsAcrossSessionSwitch() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))

        app.buttons["terminal.home"].tap()
        let resume = app.descendants(matching: .any)["library.active-session.show"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()

        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].exists)
        XCTAssertFalse(transportLog().contains { $0 == "end" }, "the conversation ended: \(transportLog())")
    }

    func testSwipeDownHidesWithoutEnding() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))

        dock.swipeDown()

        XCTAssertTrue(dock.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agent.launch"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["agent.launch.live-dot"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(transportLog().contains { $0 == "end" }, "the conversation ended: \(transportLog())")

        app.buttons["agent.launch"].tap()
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
    }

    func testHarnessRecordsControlCalls() {
        launchWithAgentScript("live-on-start", recordControl: true)
        app.buttons["agent.launch"].tap()
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: 5), "transport log: \(transportLog())")
        XCTAssertEqual(recordedControlCalls(), [])
        XCTAssertTrue(app.descendants(matching: .any)["agent.debug.calls"].firstMatch.exists)
    }

    func testAgentSettingsFieldsExist() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        // The Agent section runs past the bottom of the screen, so each control is scrolled to in turn.
        let controls = [
            app.textFields["agent.settings.agent-id"],
            app.textFields["agent.settings.token-endpoint"],
            app.secureTextFields["agent.settings.app-secret"],
            app.switches["agent.settings.voice"],
            app.buttons["agent.settings.save"],
        ]
        for control in controls {
            for _ in 0..<6 where !control.exists || !control.isHittable { form.swipeUp() }
            XCTAssertTrue(control.waitForExistence(timeout: 2), "\(control) is missing")
        }
    }

    func testDebugWidgetLauncherAppearsWhenEnabled() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["Open agent widget"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["agent.launch"].exists)
    }

    func testDebugWidgetTurnedOffRemovesOverlayAndRestoresLaunchButton() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["Open agent widget"].waitForExistence(timeout: 3))

        app.buttons["terminal.home"].tap()
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        XCTAssertTrue(form.waitForExistence(timeout: 3))
        let toggle = app.switches["agent.debug.widget"]
        for _ in 0..<8 where !toggle.exists || !toggle.isHittable { form.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 2))
        toggle.switches.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()

        let resume = app.descendants(matching: .any)["library.active-session.show"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.buttons["agent.launch"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open agent widget"].exists)
    }

    func testDebugWidgetShowsSetupNoteWithoutAgentConfiguration() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.staticTexts["Set up the agent in Settings first."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Open agent widget"].exists)
    }
}
