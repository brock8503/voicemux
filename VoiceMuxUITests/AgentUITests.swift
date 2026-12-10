import XCTest

final class AgentUITests: AgentUITestCase {
    func testHarnessLaunchesScriptedAgent() {
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].exists)
        XCTAssertEqual(transportLog(), [])
    }

    func testLaunchButtonStartsScriptedConversation() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 3))
        let probe = app.descendants(matching: .any)["agent.debug.transport"].firstMatch
        let started = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "start(text)"),
            object: probe
        )
        XCTAssertEqual(XCTWaiter().wait(for: [started], timeout: 5), .completed, "transport log: \(transportLog())")
    }

    /// The call goes through the real router to the recording app control, which answers it from a canned
    /// reply (the simulated server never answers tmux's capture) after holding it long enough to be seen. The
    /// hold starts when the conversation does, and on a busy simulator the checks of the running call have taken
    /// over 4 seconds, so it is held for 12.
    func testDockShowsToolCaptionThenAnswer() {
        launchWithAgentScript(
            "read-pane-on-start",
            recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "Test Case DrainTests failed", "truncated": false]],
            controlReplyDelayMs: 12000
        )
        startAgentDocked()
        let caption = app.staticTexts["agent.dock.caption"]
        let line = app.staticTexts["agent.dock.line"]
        XCTAssertTrue(caption.waitForLabel(containing: "Reading pane", timeout: 3))
        XCTAssertTrue(line.waitForLabel(containing: "Working", timeout: 2))
        XCTAssertTrue(waitForRecordedControlCall(prefix: "readPane(", timeout: 3), "calls: \(recordedControlCalls())")

        XCTAssertTrue(line.waitForLabel(containing: "DrainTests", timeout: 15))
        XCTAssertTrue(caption.waitForLabel(containing: "· lines: 40", timeout: 2), "caption: \(caption.label)")
    }

    /// Before any conversation the agent's bar shows its placeholder over the toolbar, as Home's does, with no
    /// orb in the toolbar; Home is the ✕ at the top leading corner, on the sessions, tabs and panes row.
    func testIdleBarAndTheNavigationAreAtTheTop() {
        launchWithAgentScript("live-on-start")
        let dock = app.buttons["agent.dock"]
        let key = app.buttons["terminal.toolbar-key.0"]
        let title = app.buttons["terminal.navigation.title"]
        let navigation = app.buttons["terminal.navigation"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(element("agent.dock.placeholder").exists)
        XCTAssertTrue(app.buttons["agent.dock.voice"].exists)
        XCTAssertFalse(app.buttons["agent.launch"].exists, "the toolbar still has an orb beside the bar's")
        XCTAssertLessThan(dock.frame.maxY, key.frame.minY + 1, "the bar isn't over the toolbar")
        let width = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(dock.frame.minX, width / 2, "the waiting bar still spans the screen: \(dock.frame)")
        XCTAssertLessThan(title.frame.minX, width / 4, "Title at \(title.frame)")
        XCTAssertGreaterThan(navigation.frame.midX, width * 3 / 4, "Navigation at \(navigation.frame)")
        XCTAssertEqual(title.frame.midY, navigation.frame.midY, accuracy: 3)
        XCTAssertLessThan(navigation.frame.maxY, key.frame.minY, "the navigation isn't over the terminal")
    }

    /// A tap on the waiting bar starts a text conversation in the drawer, with the composer taking the keyboard,
    /// as Home's bar does.
    func testTappingTheWaitingBarOpensTheDrawerToType() {
        launchWithAgentScript("live-on-start", dockedLaunch: false)
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        dock.tap()
        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: 3), "transport log: \(transportLog())")
        let field = app.textViews["agent.composer.field"]
        let focused = NSPredicate { _, _ in (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 3), .completed,
            "the composer didn't take the keyboard"
        )
    }

    /// The bar's orb starts voice mode from a text conversation, and brings the voice screen back once it is
    /// closed during a voice one.
    func testDockOrbStartsVoiceAndReopensItsScreen() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 3), "transport log: \(transportLog())")
        // A large sheet, stopping under the status bar with the terminal's edge showing above it, not a cover.
        XCTAssertGreaterThan(voice.frame.minY, 40, "the voice screen covers the whole screen: \(voice.frame)")

        swipeVoiceToTheDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 3))
        XCTAssertEqual(transportLog().filter { $0 == "start(voice)" }.count, 1, "transport log: \(transportLog())")
    }

    func testDockStaysAboveKeyboardToolbar() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        let toolbarKey = app.buttons["terminal.toolbar-key.0"]
        let terminal = app.otherElements["terminal.screen"]
        // At rest the terminal ends where the agent's bar's place begins, so the bar hides none of its rows.
        if !app.keyboards.firstMatch.exists {
            XCTAssertLessThanOrEqual(terminal.frame.maxY, dock.frame.minY + 1, "the terminal reaches under the dock")
        }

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
        // The keyboard covers the terminal's foot rather than shrink it, carrying the dock up over the terminal, so
        // tmux's rows don't change as it comes and goes.
        if softwareKeyboardOnScreen {
            XCTAssertGreaterThan(terminal.frame.maxY, dock.frame.minY, "the terminal shrank for the keyboard")
        }
    }

    /// The simulated server has one session, so leaving for Home and coming back stands in for a switch:
    /// either way the terminal screen goes away and another one comes in front.
    func testDockPersistsAcrossSessionSwitch() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))

        goHomeThroughMenu()
        let resume = app.descendants(matching: .any)["library.active-session.show"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()

        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].exists)
        XCTAssertFalse(transportLog().contains { $0 == "end" }, "the conversation ended: \(transportLog())")
    }

    func testSwipeDownHidesWithoutEnding() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))

        dock.swipeDown()

        XCTAssertTrue(dock.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agent.launch"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["agent.launch.live-dot"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(transportLog().contains { $0 == "end" }, "the conversation ended: \(transportLog())")

        // The toolbar's orb stands in for the bar until it is tapped.
        app.buttons["agent.launch"].tap()
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["agent.launch"].exists)
    }

    // MARK: - Expanded drawer

    /// new_window then an allowlisted run_command, answered from canned replies, each get a card in call order.
    func testExpandedDrawerShowsToolCardsInOrder() {
        launchWithAgentScript(
            "new-window-run-command",
            recordControl: true,
            controlReplies: [
                "newWindow": [String: Any](),
                "runCommand": ["pane": "%0", "text": "Package.swift\nSources", "truncated": false],
            ],
            typeFreely: true
        )
        openAgentDrawer()
        triggerScriptedText("rerun the failing test in a new window")

        let first = app.descendants(matching: .any)["agent.tool.t1"].firstMatch
        let second = app.descendants(matching: .any)["agent.tool.t2"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "done", timeout: 3))
        XCTAssertEqual(app.staticTexts["agent.tool.t1.status"].label, "done")
        XCTAssertTrue(second.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.tool.t2.status"].waitForLabel(containing: "done", timeout: 3))
        XCTAssertLessThan(first.frame.minY, second.frame.minY, "t1 \(first.frame) t2 \(second.frame)")
        let calls = recordedControlCalls()
        let windowCall = calls.firstIndex { $0.hasPrefix("newWindow(name: tests)") }
        let commandCall = calls.firstIndex { $0.hasPrefix("runCommand(ls") }
        XCTAssertNotNil(windowCall, "calls: \(calls)")
        XCTAssertNotNil(commandCall, "calls: \(calls)")
        if let windowCall, let commandCall { XCTAssertLessThan(windowCall, commandCall) }
    }

    /// A non-final agent message that grows stays one bubble, updated in place.
    func testStreamingAgentTextUpdatesSingleBubble() {
        launchWithAgentScript("stream-on-text")
        openAgentDrawer()
        triggerScriptedText("what failed")

        let agentBubbles = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.script-agent"))
        let finalText = "Looking at the pane now: DrainTests failed."
        let bubble = agentBubbles.firstMatch
        XCTAssertTrue(bubble.waitForLabel(containing: finalText, timeout: 3), "bubble: \(bubble.debugDescription)")
        XCTAssertEqual(agentBubbles.count, 1)
        XCTAssertEqual(
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.local-user")).count,
            1
        )
    }

    /// Once the conversation is no longer live the composer still takes text, to send in the next one.
    func testComposerStaysUsableWhenNotLive() {
        launchWithAgentScript("fail-on-text")
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        triggerScriptedText("boom")
        XCTAssertTrue(app.buttons["agent.drawer.voice"].waitForValue("ended", timeout: 3))

        XCTAssertTrue(field.isEnabled)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("next")
        XCTAssertEqual(field.value as? String, "next")
        XCTAssertTrue(app.buttons["agent.composer.send"].isEnabled)
    }

    /// The on-screen keyboard's Return adds a line rather than sending; the send button sends the whole text
    /// and empties the field. XCUITest can't press a hardware Return on iOS (`typeKey` delivers only the
    /// modifier), so Return and Shift-Return from a hardware keyboard are covered by `AgentComposerKeyTests`.
    func testOnScreenReturnAddsLineAndSendButtonSends() {
        launchWithAgentScript("echo")
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("first\nsecond")
        XCTAssertEqual(field.value as? String, "first\nsecond")
        XCTAssertFalse(transportLog().contains { $0.hasPrefix("send(") }, "Return sent: \(transportLog())")

        app.buttons["agent.composer.send"].tap()
        XCTAssertTrue(waitForTransportLog(containing: "send(first\nsecond)", timeout: 3), "log: \(transportLog())")
        let cleared = NSPredicate { _, _ in (field.value as? String ?? "").isEmpty }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: nil)], timeout: 3),
            .completed,
            "field: \(String(describing: field.value))"
        )
        XCTAssertTrue(app.descendants(matching: .any)["agent.bubble.local-user-1"].firstMatch.waitForExistence(timeout: 3))
    }

    /// At the medium detent the terminal above the drawer still takes touches. A tap there gives the terminal
    /// the keyboard and docks the drawer, so the keyboard never lifts the drawer over the terminal. The
    /// composer's own keyboard stays its own: the terminal doesn't take it back.
    func testTerminalStaysInteractiveBehindMediumDetent() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTerminalFirstResponder(false), "the terminal had the keyboard before the tap")

        let terminal = app.otherElements["terminal.screen"]
        let tapPoint = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        XCTAssertLessThan(tapPoint.screenPoint.y, field.frame.minY - 200, "terminal \(terminal.frame) field \(field.frame)")
        tapPoint.tap()

        XCTAssertTrue(waitForTerminalFirstResponder(true), "the tap above the drawer did not reach the terminal")
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "the terminal's keyboard didn't dock the drawer")
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(terminal.isHittable)
        XCTAssertGreaterThan(terminal.frame.height, 100, "terminal \(terminal.frame)")

        // Back up, the drawer takes the keyboard from the terminal, and its composer keeps it.
        dock.tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTerminalFirstResponder(false), "the terminal kept the keyboard under the drawer")
        field.tap()
        XCTAssertTrue(waitForKeyboardFocus(field, true), "the composer did not take the keyboard")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "the terminal took the keyboard back")
        XCTAssertTrue(waitForTerminalFirstResponder(false))
        XCTAssertTrue(drawer.exists)
    }

    /// The drawer's sheet goes each time it docks; the draft in its composer comes back with it.
    func testSwipeUpOnTheAgentComposerBringsUpTheKeyboard() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboardFocus(field, false), "the drawer came up with the keyboard")

        let start = field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -60)))
        XCTAssertTrue(waitForKeyboardFocus(field, true), "a swipe up on the composer didn't bring up the keyboard")
    }

    /// The drawer stands in for the bar and the terminal's bottom chrome while it is up, so VoiceOver reaches
    /// neither behind it: one Voice button, one composer.
    func testVoiceOverReachesNothingBehindTheDrawer() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        XCTAssertTrue(app.textViews["agent.composer.field"].waitForExistence(timeout: 3))
        for id in ["agent.dock", "agent.dock.voice", "terminal.toolbar-key.0", "terminal.composer.toggle", "terminal.keyboard"] {
            XCTAssertTrue(
                app.descendants(matching: .any)[id].firstMatch.waitForNonExistence(timeout: 2),
                "\(id) is reachable behind the drawer"
            )
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Voice'")).count, 1)
        // The top chrome stays in view and in reach over the drawer.
        for id in ["terminal.navigation.title.session", "terminal.navigation"] {
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) went with the drawer up")
        }
    }

    /// The terminal runs to the screen's bottom edge under whatever is at the bottom (the toolbar, the drawer, the
    /// compose bar), so its rows are only softened by the fade there, never cut short above the edge.
    func testTheTerminalReachesTheScreensBottomEdge() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let bottom = app.descendants(matching: .any)["terminal.surface.bottom"].firstMatch
        XCTAssertTrue(bottom.waitForExistence(timeout: 5))
        let screenBottom = app.windows.firstMatch.frame.maxY
        func expectReachesTheEdge(_ what: String) {
            let reaches = NSPredicate { _, _ in
                VoiceMuxAppUITests.aRowEndsOnTheEdge(probe: bottom, screenBottom: screenBottom)
            }
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: reaches, object: nil)], timeout: 3),
                .completed, "with \(what) the terminal ends at \(bottom.frame.maxY), the screen at \(screenBottom)"
            )
        }
        expectReachesTheEdge("the toolbar")

        app.buttons["agent.dock"].tap()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        expectReachesTheEdge("the drawer")
        dragSheet(drawer, toY: 0.98)
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 4))

        let toggle = app.buttons["terminal.composer.toggle"]
        let hittable = NSPredicate { _, _ in toggle.exists && toggle.isHittable }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: nil)], timeout: 5), .completed
        )
        toggle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch.waitForExistence(timeout: 5))
        expectReachesTheEdge("the compose bar")
    }

    /// The bottom fade mirrors the top one, so it is the same short band at the screen's bottom edge whatever is
    /// at the bottom: the toolbar, the compose bar or the drawer.
    func testBottomFadeKeepsItsHeightWhateverIsAtTheBottom() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let fadeTop = app.descendants(matching: .any)["terminal.bottom-fade.top"].firstMatch
        XCTAssertTrue(fadeTop.waitForExistence(timeout: 5))
        let screenBottom = app.windows.firstMatch.frame.maxY
        let height = screenBottom - fadeTop.frame.minY
        XCTAssertLessThanOrEqual(height, 50, "the bottom fade reaches up past the screen's edge band: \(height)")

        app.buttons["agent.dock"].tap()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        XCTAssertEqual(screenBottom - fadeTop.frame.minY, height, accuracy: 1, "the drawer moved the fade")
        dragSheet(drawer, toY: 0.98)
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 4))

        app.buttons["terminal.composer.toggle"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(screenBottom - fadeTop.frame.minY, height, accuracy: 1, "the compose bar moved the fade")
    }

    /// The toolbar's keys and buttons, and the agent bar's, take touches over their group's full height, at
    /// least 44 points, and the buttons over 44 points across; a touch near the top of that height works.
    func testToolbarControlsAreFullHeightTargets() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        for id in ["terminal.composer.toggle", "terminal.keyboard", "terminal.toolbar-key.0", "agent.dock", "agent.dock.voice"] {
            let control = app.buttons[id]
            XCTAssertTrue(control.waitForExistence(timeout: 3), "\(id) missing")
            XCTAssertGreaterThanOrEqual(control.frame.height, 44, "\(id) is \(control.frame.height) points tall")
            XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.01, "\(id) is \(control.frame.width) points wide")
        }
        app.buttons["terminal.composer.toggle"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        XCTAssertTrue(app.textViews["terminal.composer.field"].waitForExistence(timeout: 3), "a touch near its top missed")
    }

    func testComposerDraftSurvivesDocking() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("half a thought")
        XCTAssertEqual(field.value as? String, "half a thought")
        // The software keyboard lifts the drawer over the terminal; dragging the transcript puts it away.
        app.descendants(matching: .any)["agent.transcript"].firstMatch.swipeDown()
        XCTAssertTrue(waitForKeyboardFocus(field, false), "the composer kept the keyboard")

        let terminal = app.otherElements["terminal.screen"]
        let tapPoint = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        tapPoint.tap()
        XCTAssertTrue(
            drawer.waitForNonExistence(timeout: 3),
            "the tap on the terminal didn't dock the drawer: tap \(tapPoint.screenPoint) drawer \(drawer.frame) terminal \(terminal.frame)"
        )

        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        dock.tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "half a thought", "the draft was lost when the drawer docked")
        XCTAssertTrue(app.buttons["agent.composer.send"].isEnabled)
    }

    /// The compose bar's keyboard would lift the drawer over the terminal, so the drawer coming up takes it.
    func testDrawerTakesTheKeyboardFromTheComposeBar() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        app.buttons["terminal.composer.toggle"].tap()
        let composeField = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composeField.waitForExistence(timeout: 3))
        composeField.tap()
        XCTAssertTrue(waitForKeyboardFocus(composeField, true), "the compose bar didn't take the keyboard")

        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        dock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["agent.drawer"].firstMatch.waitForExistence(timeout: 3))
        // The compose bar is hidden under the drawer, out of VoiceOver's reach, so the keyboard's owner says
        // whether it let go.
        XCTAssertTrue(composeField.waitForNonExistence(timeout: 3), "the compose bar is reachable under the drawer")
        let continuity = app.otherElements["terminal.keyboard.continuity"]
        let released = NSPredicate { _, _ in (continuity.value as? String)?.hasPrefix("owner=none;") == true }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: released, object: nil)], timeout: 3),
            .completed,
            "the compose bar kept the keyboard under the drawer: \(continuity.value ?? "")"
        )
        XCTAssertTrue(waitForTerminalFirstResponder(false))
    }

    /// The drawer's medium detent leaves the terminal's location title and navigation button in view and
    /// working above it; opening the navigation menu docks the drawer.
    func testTopNavigationStaysUsableOverTheDrawer() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        let title = app.buttons["terminal.navigation.title.session"]
        let navigation = app.buttons["terminal.navigation"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(title.isHittable, "the location title hid under the drawer")
        XCTAssertTrue(navigation.isHittable, "the navigation button hid under the drawer")

        navigation.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["terminal.navigation.menu"].firstMatch.waitForExistence(timeout: 3),
            "the navigation menu didn't open over the drawer"
        )
        // The menu opens in place, above the drawer, which stays up.
        XCTAssertTrue(drawer.exists, "the drawer went down for the navigation menu")
    }

    /// A presentation from the terminal docks the drawer first, so the two sheets never race, and the drawer
    /// stays docked once that presentation closes.
    func testSessionSwitcherDocksTheDrawerFirst() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        // The Sessions button is under the medium detent; this reaches the same path from above it.
        app.buttons["agent.debug.show-sessions"].tap()

        let switcher = app.descendants(matching: .any)["terminal.sessions.sheet"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 5), "the session switcher didn't come up")
        XCTAssertFalse(drawer.exists, "the drawer is still up under the switcher")

        app.buttons["terminal.sessions.close"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(drawer.exists, "the drawer came back after the switcher closed")
        XCTAssertTrue(app.buttons["agent.dock"].exists)
    }

    /// The session switcher's New Session button fills the bar at the sheet's foot and opens the new session form,
    /// and Back comes to the switcher with the button ready again. Its style differs before iOS 26 (bordered, not
    /// glass: `TerminalSelectionSheetActionButton`), so the iOS 18 runs check it too.
    func testTheSessionSwitchersNewSessionButtonFillsItsBarAndOpensTheForm() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.debug.show-sessions"].tap()
        let switcher = app.descendants(matching: .any)["terminal.sessions.sheet"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 5), "the session switcher didn't come up")

        let newSession = app.buttons["terminal.sessions.new"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 3))
        XCTAssertTrue(newSession.isHittable, "New Session is covered")
        XCTAssertTrue(newSession.isEnabled, "New Session is off with a saved server")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "session-switcher-new-session"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // A bar across the sheet's foot, as tall as its 44 pt bar (`TerminalSelectionSheetLayout`); the glass and the
        // bordered style each draw a little inside it, so the checks allow for either.
        let button = newSession.frame
        XCTAssertTrue((40...48).contains(button.height), "New Session doesn't fill its bar's height: \(button)")
        XCTAssertGreaterThan(button.width, switcher.frame.width * 0.8, "New Session doesn't span the sheet: \(button)")
        XCTAssertEqual(
            button.midX, switcher.frame.midX, accuracy: 2, "New Session is off the sheet's middle: \(button)"
        )

        newSession.tap()
        XCTAssertTrue(app.textFields["connection.session"].waitForExistence(timeout: 3), "the form didn't open")
        let back = app.navigationBars["New Session"].buttons["Sessions"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        XCTAssertTrue(newSession.waitForExistence(timeout: 3))
        XCTAssertTrue(newSession.isHittable, "New Session is covered after Back")

        app.buttons["terminal.sessions.close"].tap()
        XCTAssertTrue(switcher.waitForNonExistence(timeout: 5))
    }

    /// The shell's own presentations wait for the drawer too: a tool that needs the server's sign-in fixed
    /// brings the drawer down to the dock, then the setup sheet up.
    func testConnectionSetupDocksTheDrawerFirst() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        // The same request a tool opening a session makes, from above the medium detent.
        app.buttons["agent.debug.repair-server"].tap()

        let host = app.textFields["connection.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 5), "the connection setup sheet didn't come up")
        XCTAssertFalse(drawer.exists, "the drawer is still up under the setup sheet")
        XCTAssertTrue(app.buttons["agent.dock"].exists, "the agent didn't stay docked")
    }

    /// Scrolled up to read history, a late reply doesn't move the reader; a pill says it came, and tapping it
    /// goes to the bottom.
    func testNewMessagesPillAppearsWhenScrolledUp() {
        launchWithAgentScript("late-reply-on-text", autoSend: "go")
        openAgentDrawer()
        let transcript = app.descendants(matching: .any)["agent.transcript"].firstMatch
        // In the transcript: the dock under the drawer shows the latest line too.
        let lastEarly = transcript.staticTexts["Reading the test log, part 12 of 12."]
        XCTAssertTrue(lastEarly.waitForExistence(timeout: 3))
        // The script sends the late reply 15 s after the early ones, which come as the conversation starts. That
        // gap has to outlast this test's own steps (opening the drawer, finding the last early reply, the
        // swipe), each a query or a gesture that takes seconds on a busy runner: at 7 s the reply sometimes came
        // while the transcript still followed, and no pill was due. Load-bound, so the gap is generous.
        let late = transcript.staticTexts["Late reply: DrainTests is fixed."]
        XCTAssertFalse(late.exists, "the late reply came before the swipe: the script's gap was shorter than the test's steps")
        transcript.swipeDown()
        XCTAssertFalse(lastEarly.isHittable, "the swipe didn't scroll the transcript up")

        let pill = app.buttons["agent.transcript.new-messages"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "no pill for the late reply")
        XCTAssertFalse(late.exists && late.isHittable, "the transcript jumped to the late reply")

        pill.tap()
        let atBottom = NSPredicate { _, _ in late.exists && late.isHittable }
        // Once seen covered at the bottom for 3 s; what covers it then is attached.
        let probeResult = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: atBottom, object: nil)], timeout: 3)
        if probeResult != .completed {
            let dump = XCTAttachment(string: app.debugDescription)
            dump.name = "tree when the late reply wasn't hittable"
            dump.lifetime = .keepAlways
            add(dump)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "screen when the late reply wasn't hittable"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertEqual(
            probeResult,
            .completed,
            "late \(late.exists) \(late.frame) transcript \(transcript.frame) pill \(pill.exists)"
        )
        XCTAssertTrue(pill.waitForNonExistence(timeout: 2))
    }

    private func waitForTerminalFirstResponder(_ expected: Bool, timeout: TimeInterval = 5) -> Bool {
        let marker = app.otherElements["terminal.keyboard.continuity"]
        let predicate = NSPredicate { _, _ in
            (marker.value as? String)?.contains("firstResponder=\(expected);") == true
        }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout) == .completed
    }

    private func waitForKeyboardFocus(_ element: XCUIElement, _ focused: Bool, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate { _, _ in (element.value(forKey: "hasKeyboardFocus") as? Bool ?? false) == focused }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout) == .completed
    }

    func testHarnessRecordsControlCalls() {
        launchWithAgentScript("live-on-start", recordControl: true)
        startAgentDocked()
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
        XCTAssertFalse(app.buttons["agent.dock"].exists)
    }

    func testDebugWidgetTurnedOffRemovesOverlayAndRestoresLaunchButton() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["Open agent widget"].waitForExistence(timeout: 3))

        goHomeThroughMenu()
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        XCTAssertTrue(form.waitForExistence(timeout: 3))
        let toggle = app.switches["agent.debug.widget"]
        for _ in 0..<8 where !toggle.exists || !toggle.isHittable { form.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 2))
        toggle.switches.firstMatch.tap()
        // Settled before leaving Settings, so the terminal comes back with the widget off.
        XCTAssertTrue(toggle.waitForValue("0", timeout: 3), "the switch didn't turn off: \(String(describing: toggle.value))")
        app.navigationBars.buttons.firstMatch.tap()

        let resume = app.descendants(matching: .any)["library.active-session.show"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 5))
        // The widget's overlay can still be going as the dock comes back.
        XCTAssertTrue(app.buttons["Open agent widget"].waitForNonExistence(timeout: 3), "the widget stayed after it was turned off")
    }

    func testDebugWidgetShowsSetupNoteWithoutAgentConfiguration() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.staticTexts["Set up the agent in Settings first."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Open agent widget"].exists)
    }

    // MARK: - Approvals

    private static var runCommandReply: [String: Any] { [
        "runCommand": ["pane": "%0", "text": "[api] listening on :8080", "truncated": false],
    ] }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Nothing runs until Run is tapped; the pane it runs in is outlined behind the drawer meanwhile.
    func testApproveRunsTheCommand() {
        launchWithAgentScript("run-command-needs-approval", recordControl: true, controlReplies: Self.runCommandReply)
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Tap to review", timeout: 3))
        dock.tap()

        XCTAssertTrue(element("agent.approval.t1").waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["agent.approval.t1.title"].label, "Run a command")
        XCTAssertEqual(app.staticTexts["agent.approval.t1.detail"].label, "make serve ENV=staging")
        XCTAssertEqual(app.staticTexts["agent.approval.t1.location"].label, "in window-0 · ~")
        XCTAssertEqual(app.buttons["agent.approval.t1.run"].label, "Run: make serve ENV=staging")
        XCTAssertTrue(element("agent.highlight").waitForExistence(timeout: 2), "the pane isn't outlined")
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before approval")

        app.buttons["agent.approval.t1.run"].tap()
        XCTAssertTrue(
            waitForRecordedControlCall(prefix: "runCommand(make serve ENV=staging", timeout: 3),
            "calls: \(recordedControlCalls())"
        )
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "done", timeout: 3))
        XCTAssertTrue(element("agent.highlight").waitForNonExistence(timeout: 2), "the outline outlived the approval")
        XCTAssertEqual(recordedControlCalls().filter { $0.hasPrefix("runCommand") }.count, 1)
    }

    /// Deny never runs the tool and tells the agent the user denied it.
    func testDenyNeverRunsAndAgentIsTold() {
        launchWithAgentScript("close-window-approval", recordControl: true)
        openAgentDrawer()

        XCTAssertTrue(element("agent.approval.t1").waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["agent.approval.t1.title"].label, "Close window window-0")
        XCTAssertTrue(app.buttons["agent.approval.t1.run"].label.hasPrefix("Close: "), app.buttons["agent.approval.t1.run"].label)
        XCTAssertTrue(element("agent.highlight").waitForExistence(timeout: 2), "the window isn't outlined")

        app.buttons["agent.approval.t1.deny"].tap()
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "denied", timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "toolResult(t1)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("closeWindow") }, "calls: \(recordedControlCalls())")
        XCTAssertFalse(element("agent.approval.t1").exists)
    }

    /// A call the host server (MCP) holds gets a card from "Tap to review"; Run answers the host server, runs
    /// nothing in the app, and outlines nothing in the terminal.
    func testMCPApprovalRunAnswersTheHostServer() {
        launchWithAgentScript("mcp-approval", recordControl: true, hostServerName: "mac-mini")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Tap to review", timeout: 3))
        dock.tap()

        XCTAssertTrue(element("agent.approval.mcp:t9").waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["agent.approval.mcp:t9.title"].label, "Run a command on the host")
        XCTAssertEqual(app.staticTexts["agent.approval.mcp:t9.detail"].label, "make deploy")
        XCTAssertEqual(app.staticTexts["agent.approval.mcp:t9.location"].label, "in work:1 on mac-mini via host server")
        XCTAssertEqual(app.buttons["agent.approval.mcp:t9.run"].label, "Run: make deploy")
        XCTAssertFalse(element("agent.highlight").exists, "an MCP call has no pane to outline")

        app.buttons["agent.approval.mcp:t9.run"].tap()
        XCTAssertTrue(waitForTransportLog(containing: "mcpApproval(t9,true)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(app.staticTexts["agent.tool.mcp:t9.status"].waitForLabel(containing: "running", timeout: 3))
        XCTAssertFalse(transportLog().contains { $0.hasPrefix("toolResult") }, "transport log: \(transportLog())")
        XCTAssertTrue(recordedControlCalls().isEmpty, "calls: \(recordedControlCalls())")
    }

    /// With Settings' switch turned on mid-conversation, a command the agent types runs without a card; the one
    /// already waiting still does.
    func testTypeFreelyInSettingsSkipsCardForTyping() {
        launchWithAgentScript("run-command-needs-approval", recordControl: true, controlReplies: Self.runCommandReply)
        openAgentDrawer()
        XCTAssertTrue(element("agent.approval.t1").waitForExistence(timeout: 3))

        letTheAgentTypeFreelyInSettings()

        triggerScriptedText("again")
        XCTAssertTrue(waitForRecordedControlCall(prefix: "runCommand(make test", timeout: 3), "calls: \(recordedControlCalls())")
        // Longer than the call takes alone: the terminal is still settling from the trip to Settings.
        XCTAssertTrue(app.staticTexts["agent.tool.t2.status"].waitForLabel(containing: "done", timeout: 8))
        XCTAssertFalse(element("agent.approval.t2").exists, "a card came up for a call that types freely")
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand(make serve") }, "the earlier call ran unapproved")
    }

    /// "Tap to review" opens the drawer at the card even when the agent kept talking after it.
    func testTapToReviewScrollsToTheCard() {
        launchWithAgentScript("review-approval-after-messages", recordControl: true)
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Tap to review", timeout: 5))
        dock.tap()

        let run = app.buttons["agent.approval.t1.run"]
        let shown = NSPredicate { _, _ in run.exists && run.isHittable }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 4),
            .completed,
            "run \(run.exists) \(run.frame)"
        )
        let last = element("agent.transcript").staticTexts["While that waits, here is part 12 of 12 of what I found in the server log."]
        XCTAssertFalse(last.exists && last.isHittable, "the drawer opened at the end, not at the card")
    }

    // MARK: Voice mode

    private static var readPaneReply: [String: Any] { [
        "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false],
    ] }

    /// The bar's orb starts voice mode: the full-screen orb, what the agent said, what it heard and its last
    /// tools.
    // MARK: One sheet, two heights

    /// Drags the agent's sheet by its top edge to `y`, a fraction of the screen's height.
    private func dragSheet(_ sheet: XCUIElement, toY y: CGFloat) {
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 6))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
    }

    /// Swipes the voice screen down to the drawer's height.
    private func swipeVoiceToTheDrawer() {
        dragSheet(app.otherElements["agent.voice"], toY: 0.6)
        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 4), "swiping voice down showed no drawer")
    }

    /// Swipes the voice screen down to the drawer, then the drawer down to the dock (the Ask bar on Home).
    private func swipeVoiceToTheDock() {
        swipeVoiceToTheDrawer()
        dragSheet(element("agent.drawer"), toY: 0.98)
        XCTAssertTrue(element("agent.drawer").waitForNonExistence(timeout: 4), "swiping the drawer down kept it")
    }

    /// Choosing another window in the menu over the voice sheet switches the terminal underneath, and the sheet
    /// stays up at its height.
    func testChoosingAWindowFromTheSheetsMenuKeepsTheSheet() {
        launchWithAgentScript(
            "voice-captions", recordControl: true, controlReplies: Self.readPaneReply, tmuxWindows: Self.activityWindows
        )
        startVoiceMode()
        let voice = app.otherElements["agent.voice"]
        let sheetTop = voice.frame.minY
        app.buttons["agent.voice.navigation.title"].tap()
        let logs = app.buttons["terminal.navigation.window.logs.connect"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "the windows menu didn't open over the sheet")
        logs.tap()

        let title = app.buttons["agent.voice.navigation.title"]
        XCTAssertTrue(title.waitForLabel(containing: "logs", timeout: 4), "the terminal didn't switch: \(title.label)")
        XCTAssertTrue(voice.exists, "choosing a window took the sheet down")
        XCTAssertEqual(voice.frame.minY, sheetTop, accuracy: 2, "choosing a window moved the sheet")
        XCTAssertFalse(transportLog().contains("end"))
    }

    /// Carrying a docked text conversation into voice from the bar's orb opens the voice screen at its own, full
    /// height, as starting voice fresh does, not at the drawer's.
    func testCarryingAConversationIntoVoiceOpensAtFullHeight() {
        launchWithAgentScript("voice-captions")
        startAgentDocked()
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 4))
        let atFullHeight = NSPredicate { _, _ in voice.frame.minY < self.app.frame.height * 0.25 }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: atFullHeight, object: nil)], timeout: 3),
            .completed, "the voice screen opened at \(voice.frame.minY), not at full height"
        )
    }

    /// Taps each part of a location row and the navigation button: the terminal's menu opens right there, over
    /// the agent's sheet, which stays at its height, and a second tap on the same part closes it.
    private func expectEachPartOpensTheMenuInPlace(prefix: String, sheet: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"].firstMatch
        let sheetTop = sheet.frame.minY
        for part in ["navigation.title.session", "navigation.title", "navigation.title.pane", "navigation"] {
            let button = app.buttons["\(prefix).\(part)"]
            guard button.waitForExistence(timeout: 2) else {
                XCTAssertNotEqual(part, "navigation", "\(prefix) has no navigation button", file: file, line: line)
                continue
            }
            button.tap()
            XCTAssertTrue(menu.waitForExistence(timeout: 3), "\(prefix).\(part) opened no menu", file: file, line: line)
            XCTAssertTrue(sheet.exists, "\(prefix).\(part) took the sheet down", file: file, line: line)
            XCTAssertEqual(sheet.frame.minY, sheetTop, accuracy: 2, "\(prefix).\(part) moved the sheet", file: file, line: line)
            button.tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "\(prefix).\(part) didn't close the menu", file: file, line: line)
        }
    }

    /// While the terminal's menu is open over the voice screen a soft shade dims the screen behind it, so the
    /// glass menu reads over the glowing orb; a tap on the shade closes the menu, the shade goes with it, and the
    /// voice screen stays.
    func testTheMenuOverTheVoiceScreenDimsItAndATapOnTheShadeClosesIt() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        let voice = app.otherElements["agent.voice"]
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"].firstMatch
        XCTAssertTrue(app.buttons["agent.voice.navigation"].waitForExistence(timeout: 3))
        // The glow around the orb, left of centre, clear of the menu at the top trailing corner.
        let probe = CGRect(x: voice.frame.minX + 24, y: voice.frame.midY - 20, width: 80, height: 40)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let before = luminance(of: probe)

        app.buttons["agent.voice.navigation"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3), "the menu didn't open")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let dimmed = luminance(of: probe)
        XCTAssertLessThan(dimmed, before * 0.8, "no shade behind the menu: \(before) then \(dimmed)")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "voice-menu-shade"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.75)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3), "a tap on the shade didn't close the menu")
        XCTAssertTrue(voice.exists, "a tap on the shade took the voice screen down")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(luminance(of: probe), before, accuracy: before * 0.1, "the shade stayed after the menu closed")
    }

    /// The mean luminance of `rect` of the screen, in points, from 0 (black) to 1 (white).
    private func luminance(of rect: CGRect) -> Double {
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage else { return -1 }
        let scale = CGFloat(cgImage.width) / image.size.width
        let crop = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .integral
        guard let region = cgImage.cropping(to: crop) else { return -1 }
        let width = region.width, height = region.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return -1 }
        context.draw(region, in: CGRect(x: 0, y: 0, width: width, height: height))
        var total = 0.0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            total += 0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])
        }
        return total / Double(width * height) / 255
    }

    /// At the voice screen's height the sheet's own row opens the menu over the voice screen; at the drawer's, the
    /// terminal's row above it opens the menu above the drawer. Neither docks the agent or ends the conversation.
    func testTheLocationRowOpensTheMenuInPlaceAtEachHeight() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        let voice = app.otherElements["agent.voice"]
        expectEachPartOpensTheMenuInPlace(prefix: "agent.voice", sheet: voice)

        swipeVoiceToTheDrawer()
        let drawer = element("agent.drawer")
        expectEachPartOpensTheMenuInPlace(prefix: "terminal", sheet: drawer)
        XCTAssertFalse(transportLog().contains("end"), "opening the menu ended the conversation")
    }

    /// The terminal's location row and the voice screen's copy of it are never both on screen: at the voice
    /// screen's height only the sheet's shows, and at the drawer's only the terminal's.
    func testOnlyOneLocationRowShowsAtEachHeight() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        let sheetRow = app.buttons["agent.voice.navigation"]
        let terminalRow = app.buttons["terminal.navigation"]
        XCTAssertTrue(sheetRow.waitForExistence(timeout: 3))
        XCTAssertTrue(sheetRow.isHittable)
        // Transparent and out of reach; XCUITest still lists it.
        let terminalRowGone = NSPredicate { _, _ in !terminalRow.exists || !terminalRow.isHittable }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: terminalRowGone, object: nil)], timeout: 3),
            .completed, "the terminal's row shows above the voice sheet"
        )

        swipeVoiceToTheDrawer()
        XCTAssertTrue(sheetRow.waitForNonExistence(timeout: 3), "the voice screen's row stayed with the drawer")
        XCTAssertTrue(terminalRow.waitForExistence(timeout: 3), "the terminal's row didn't come back over the drawer")
        XCTAssertTrue(terminalRow.isHittable)
    }

    /// Dragging the text drawer to full height starts voice, as its orb does.
    func testDraggingTheDrawerUpStartsVoice() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()

        dragSheet(element("agent.drawer"), toY: 0.05)

        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["agent.voice.activity"].exists)
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 3), "transport log: \(transportLog())")
    }

    /// Swiping voice down lands on the drawer with the conversation still in voice; swiping again docks it.
    func testSwipingVoiceDownShowsTheDrawerAndKeepsTalking() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()

        dragSheet(app.otherElements["agent.voice"], toY: 0.6)

        let drawer = element("agent.drawer")
        XCTAssertTrue(drawer.waitForExistence(timeout: 4))
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agent.drawer.voice"].waitForValue("connected", timeout: 3))

        dragSheet(drawer, toY: 0.98)

        XCTAssertTrue(drawer.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 3))
        XCTAssertFalse(transportLog().contains("end"), "swiping down ended the conversation")
    }

    /// While the drawer's composer has the keyboard, the sheet stays at the drawer's height and never starts voice.
    func testTheKeyboardKeepsTheDrawerAtMedium() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        let focused = NSPredicate { _, _ in (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 3), .completed,
            "the composer didn't take the keyboard"
        )

        dragSheet(element("agent.drawer"), toY: 0.05)

        XCTAssertFalse(app.otherElements["agent.voice"].waitForExistence(timeout: 2), "a drag reached voice")
        XCTAssertTrue(element("agent.drawer").exists)
        XCTAssertFalse(transportLog().contains("start(voice)"), "transport log: \(transportLog())")
    }

    /// Without the microphone, dragging up falls back to the drawer with the banner, as the orb does.
    func testDraggingUpWithoutTheMicrophoneStaysInTheDrawer() {
        app.launchEnvironment["VOICEMUX_UI_TEST_MIC_PERMISSION"] = "denied"
        launchWithAgentScript("live-on-start")
        openAgentDrawer()

        dragSheet(element("agent.drawer"), toY: 0.05)

        XCTAssertTrue(
            app.staticTexts["agent.audio.banner"].waitForLabel(containing: "VoiceMux can't use the microphone", timeout: 4)
        )
        XCTAssertTrue(element("agent.drawer").exists)
        XCTAssertFalse(app.otherElements["agent.voice"].exists)
        let drawer = element("agent.drawer")
        XCTAssertGreaterThan(drawer.frame.minY, app.frame.height / 3, "the drawer stayed at full height: \(drawer.frame)")
    }

    private func startVoiceMode() {
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 3))
    }

    func testVoiceModeShowsCaptionsAndTicker() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "Health checks are returning 200", timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.voice.heard"].label.hasPrefix("You: "), app.staticTexts["agent.voice.heard"].label)
        XCTAssertTrue(app.staticTexts["agent.voice.heard"].label.contains("is it healthy now?"))
        XCTAssertTrue(app.staticTexts["agent.voice.activity"].waitForLabel(containing: "SPEAKING", timeout: 3))
        XCTAssertTrue(element("agent.voice.tool.t1").waitForLabel(containing: "read_pane, done", timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertFalse(transportLog().contains("start(text)"), "the long press also started a text conversation")
        XCTAssertFalse(app.buttons["agent.dock"].exists, "the dock shows under the voice screen")
    }

    /// The ticker names where each call acted, as the tabs name the window.
    func testVoiceTickerNamesTheTarget() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        let chip = element("agent.voice.tool.t1")
        XCTAssertTrue(chip.waitForLabel(containing: "read_pane, done, ", timeout: 3), chip.label)
        XCTAssertTrue(
            chip.label.range(of: #"read_pane, done, \S+"#, options: .regularExpression) != nil, chip.label)
    }

    /// A call takes the microphone: the voice screen says so, and so does the dock once the screen is closed,
    /// in its caption line; tapping it there resumes.
    func testPausedForACallShowsInTheDockAndResumes() {
        launchWithAgentScript("voice-interruption")
        startVoiceMode()
        XCTAssertTrue(app.buttons["agent.voice.banner"].waitForExistence(timeout: 4))
        XCTAssertTrue(waitForTransportLog(containing: "mic(true)", timeout: 3), "transport log: \(transportLog())")

        swipeVoiceToTheDock()
        let cue = app.buttons["agent.dock.paused"]
        XCTAssertTrue(cue.waitForExistence(timeout: 3))
        XCTAssertEqual(cue.label, "Paused for a call. Tap to resume.")

        cue.tap()
        XCTAssertTrue(waitForTransportLog(containing: "mic(false)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(cue.waitForNonExistence(timeout: 3))
        XCTAssertTrue(element("agent.drawer").waitForNonExistence(timeout: 1), "the tap opened the drawer too")
    }

    func testPausedForACallShowsInTheDrawerHeaderAndResumes() {
        launchWithAgentScript("voice-interruption")
        startVoiceMode()
        XCTAssertTrue(app.buttons["agent.voice.banner"].waitForExistence(timeout: 4))

        swipeVoiceToTheDrawer()
        let cue = app.buttons["agent.drawer.paused"]
        XCTAssertTrue(cue.waitForExistence(timeout: 3))

        cue.tap()
        XCTAssertTrue(waitForTransportLog(containing: "mic(false)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(cue.waitForNonExistence(timeout: 3))
    }

    func testSwipeDownReturnsToDrawer() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        XCTAssertFalse(app.buttons["agent.voice.keyboard"].exists, "the voice screen still has a keyboard button")
        XCTAssertFalse(app.buttons["agent.voice.minimize"].exists, "the voice screen still has a minimize button")

        swipeVoiceToTheDrawer()

        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agent.drawer.voice"].waitForValue("connected", timeout: 3))
        XCTAssertFalse(transportLog().contains("end"), "switching to the keyboard ended the conversation")
    }

    /// The agent takes a voice conversation Home, which hosts the drawer too: swiping voice down shows the
    /// drawer on Home, the terminal kept behind staying there, and the conversation still live.
    func testSwipeDownOnHomeOpensTheDrawerOnHome() {
        launchWithAgentScript("voice-go-home")
        startVoiceMode()
        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "home screen", timeout: 4))

        swipeVoiceToTheDrawer()

        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 4))
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["library.list"].exists, "Home isn't behind the drawer")
        XCTAssertFalse(terminalIsInFront, "the terminal opened")
        XCTAssertFalse(transportLog().contains("end"), "leaving the voice screen ended the conversation")
    }

    /// Swiping the voice screen all the way down on Home goes back to the Ask bar: no terminal, no dock.
    func testSwipingDownOnHomeReturnsToTheAskBar() {
        launchWithAgentScript("voice-go-home")
        startVoiceMode()
        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "home screen", timeout: 4))

        swipeVoiceToTheDock()

        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["agent.ask-bar"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["agent.ask-bar"].isHittable, "Home isn't on screen")
        XCTAssertFalse(terminalIsInFront, "the terminal opened")
        let dock = app.buttons["agent.dock"]
        XCTAssertFalse(dock.exists && dock.isHittable, "the dock shows on Home")
        XCTAssertFalse(element("agent.drawer").exists)
        XCTAssertFalse(transportLog().contains("end"), "leaving the voice screen ended the conversation")
    }

    /// The agent asks by voice, the ticker shows "!", and nothing runs until the card in the drawer is tapped.
    func testApprovalInVoiceModeRequiresTap() {
        launchWithAgentScript("voice-approval", recordControl: true, controlReplies: Self.runCommandReply)
        startVoiceMode()
        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "I need your OK", timeout: 3))
        let chip = app.buttons["agent.voice.tool.t1"]
        XCTAssertTrue(chip.waitForLabel(containing: "run_command, needs approval", timeout: 3), chip.label)
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before approval")

        chip.tap()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        let run = app.buttons["agent.approval.t1.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before the tap")

        run.tap()
        XCTAssertTrue(
            waitForRecordedControlCall(prefix: "runCommand(make serve ENV=staging", timeout: 3),
            "calls: \(recordedControlCalls())"
        )
    }

    func testEndButtonEndsTheVoiceConversation() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()

        app.buttons["agent.voice.end"].tap()

        // First: the dock shows the end line for only `AgentSession.endedLineDuration` (4 s) from the tap, and
        // each wait before it would spend a second or more of that.
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "ended", timeout: 3))
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 3), "transport log: \(transportLog())")
    }

    func testMuteButtonMutesTheMicrophone() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        let mute = app.buttons["agent.voice.mute"]
        XCTAssertEqual(mute.label, "Mute microphone")

        mute.tap()

        XCTAssertTrue(waitForTransportLog(containing: "mic(true)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertTrue(mute.waitForLabel(containing: "Unmute microphone", timeout: 3))
    }

    /// Voice from the drawer docks the drawer first, then covers the screen; the sheet and the cover never race.
    func testVoiceButtonInTheDrawerSwitchesToVoiceMode() {
        launchWithAgentScript("live-on-start")
        openAgentDrawer()

        app.buttons["agent.drawer.voice"].tap()

        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 4))
        XCTAssertFalse(element("agent.drawer").exists)
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 3), "transport log: \(transportLog())")
    }

    func testDeniedMicrophoneOpensTheDrawerWithTheBanner() {
        app.launchEnvironment["VOICEMUX_UI_TEST_MIC_PERMISSION"] = "denied"
        launchWithAgentScript("live-on-start")
        startVoiceFromDock()

        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.audio.banner"].waitForLabel(containing: "VoiceMux can't use the microphone", timeout: 3))
        XCTAssertTrue(app.buttons["agent.audio.banner.settings"].exists)
        XCTAssertFalse(app.otherElements["agent.voice"].exists)
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: 3), "transport log: \(transportLog())")
    }

    /// While the agent has the microphone, the compose bar's dictation button is off.
    func testComposerDictationIsOffWhileVoiceIsLive() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        startVoiceMode()
        swipeVoiceToTheDrawer()
        let drawer = element("agent.drawer")
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3))

        app.buttons["terminal.composer.toggle"].tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertFalse(mic.isEnabled, "dictation can start while the agent has the microphone")
    }

    // MARK: Live activity

    /// What the agent reads is outlined, with the verb in a chip, while it reads and a while after. The read
    /// answers at once, so the outline is seen in its linger, which starts before the test can look: 15 s.
    func testReadPaneOutlinesFocusedPaneWithVerb() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 15000, autoSend: "what's on screen",
            controlReplies: Self.readPaneReply
        )
        startAgentDocked()
        let outline = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'agent.highlight.pane.'")).firstMatch
        XCTAssertTrue(outline.waitForExistence(timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertEqual(outline.identifier, "agent.highlight.pane.%0")
        XCTAssertEqual(outline.value as? String, "reading")
        XCTAssertFalse(element("agent.highlight").exists, "the action drew plan 08's approval outline")
    }

    /// The simulated server's windows for the live activity tests: `window-0` with panes %0 and %1 side by
    /// side, on screen, and `3:logs` with pane %4 behind it.
    private static let activityWindows = #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    /// new_window names no window of its own: the tab of the window it makes is outlined, seen in its 15 s
    /// linger, as the call ends before the test can look.
    func testNewWindowPulsesItsTab() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 15000, autoSend: "open a tests window",
            typeFreely: true, tmuxWindows: Self.activityWindows
        )
        startAgentDocked()
        // The new window is the third, at index 4 after 0 and 3.
        let tab = element("agent.highlight.window.4")
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "calls: \(recordedControlCalls())")
        XCTAssertEqual(tab.value as? String, "new window")
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertFalse(title.label.hasSuffix("window-0"), "the new window isn't on screen: \(title.label)")
        XCTAssertFalse(app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'agent.highlight.pane.'")).firstMatch.exists)
    }

    /// The typing indicator stays up while a long paste runs, not just for its start. The paste is held 12 s
    /// from the call: on a busy simulator the test reaches its checks of the running paste several seconds in.
    func testTypingIndicatorCoversWholePaste() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 0, autoSend: "type make test",
            controlReplies: ["typeText": [String: Any]()], controlReplyDelayMs: 12000, typeFreely: true
        )
        startAgentDocked()
        let indicator = element("agent.typing-indicator")
        XCTAssertTrue(indicator.waitForExistence(timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertEqual(element("agent.highlight.pane.%0").value as? String, "typing")
        // Well past the 0.6 s a highlight is shown at least, the paste still runs: the indicator holds for 2 s.
        XCTAssertFalse(indicator.waitForNonExistence(timeout: 2), "the indicator went before the paste finished")
        XCTAssertFalse(app.staticTexts["agent.dock.line"].label.contains("Typed make test"), "the paste finished early")
        XCTAssertTrue(indicator.waitForNonExistence(timeout: 15), "the indicator outlived the paste")
    }

    /// A pane that closes takes its outline with it, while the action on it still lingers.
    func testHighlightDropsWhenPaneFrameDisappears() {
        launchWithAgentScript(
            // The read lingers through the close, so only the pane's frame going can take its outline away.
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "read the other pane",
            controlReplies: Self.readPaneReply, tmuxWindows: Self.activityWindows
        )
        startAgentDocked()
        let outline = element("agent.highlight.pane.%1")
        XCTAssertTrue(outline.waitForExistence(timeout: 4), "calls: \(recordedControlCalls())")
        XCTAssertEqual(outline.value as? String, "reading")

        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 3))
        dock.tap()
        triggerScriptedText("close the other pane")
        let run = app.buttons["agent.approval.c1.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        XCTAssertTrue(element("agent.highlight").waitForExistence(timeout: 2), "the pane isn't outlined for approval")

        run.tap()
        XCTAssertTrue(waitForRecordedControlCall(prefix: "closePane(%1)", timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertTrue(app.staticTexts["agent.tool.c1.status"].waitForLabel(containing: "done", timeout: 3))
        XCTAssertTrue(outline.waitForNonExistence(timeout: 2), "the outline outlived its pane")
        XCTAssertFalse(element("agent.highlight").exists)
        XCTAssertFalse(element("agent.activity-chip").exists, "the closed pane went to the off-screen chip")
    }

    /// The agent's focus_pane on the hidden pane of another, zoomed window shows that pane and no other: the
    /// window's active pane never shows on the way. It selected the window first and its pane after, so tmux showed
    /// the window with its old active pane, a round trip before the chosen one.
    func testFocusingAnotherWindowsHiddenPaneNeverShowsItsActivePane() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launchWithAgentScript(
            "activity-highlight", typeFreely: true,
            tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":1,"name":"window-1","panes":[1,2]}]"#
        )
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let mark = try loggedEvents().last?.number ?? 0

        openAgentDrawer()
        triggerScriptedText("show the hidden pane")
        XCTAssertTrue(app.staticTexts["agent.tool.f1.status"].waitForLabel(containing: "done", timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let shown = try loggedEvents().filter { $0.number > mark && $0.name == "pane.switched" }.compactMap { $0.to }
        XCTAssertEqual(shown, ["2"], "focus_pane showed panes \(shown) on its way to pane 2")
    }

    /// The drawer's composer warms dictation as it appears, so the first tap on its mic doesn't load the speech
    /// model; each time the drawer shows, its composer is new.
    func testTheDrawersComposerPreparesDictationAsItAppears() throws {
        launchWithAgentScript("echo")
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10))
        let mark = try loggedEvents().last?.number ?? 0

        openAgentDrawer()
        let probe = element("terminal.log.events")
        let prepared = NSPredicate { _, _ in
            ((probe.value as? String) ?? "").split(separator: "\n").contains { line in
                let words = line.split(separator: " ")
                return (Int(words.first ?? "") ?? 0) > mark && words.contains("prepare.requested")
                    && words.contains("from=drawer")
            }
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: prepared, object: nil)], timeout: 5), .completed,
            "the drawer's composer didn't prepare dictation"
        )
    }

    /// The numbered log events the `terminal.log.events` probe keeps, with each one's `to` field.
    private func loggedEvents() throws -> [(number: Int, name: String, to: String?)] {
        let probe = element("terminal.log.events")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no log events probe")
        let text = try XCTUnwrap(probe.value as? String, "the log events probe has no value")
        return text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 2, let number = Int(words[0]) else { return nil }
            let to = words.dropFirst(2).first { $0.hasPrefix("to=") }.map { String($0.dropFirst(3)) }
            return (number, words[1], to)
        }
    }

    /// An action in a window not on screen is named in a chip, not outlined; tapping it shows that window.
    func testOffscreenActionShowsChipAndJumps() {
        launchWithAgentScript(
            // Long enough to tap the chip and see the window while the read still lingers.
            "activity-highlight", recordControl: true, highlightLingerMs: 20000, autoSend: "read the logs",
            controlReplies: Self.readPaneReply, tmuxWindows: Self.activityWindows
        )
        startAgentDocked()
        let chip = app.buttons["agent.activity-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 4), "calls: \(recordedControlCalls())")
        XCTAssertTrue(chip.waitForLabel(containing: "Agent is reading pane %4 in 3:logs", timeout: 3), chip.label)
        XCTAssertFalse(element("agent.highlight.pane.%4").exists, "a pane not on screen is outlined")

        let terminal = app.otherElements["terminal.screen"]
        let viewportWithChip = terminal.frame

        chip.tap()
        XCTAssertTrue(waitForRecordedControlCall(prefix: "focusPane(%4)", timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertTrue(
            element("agent.highlight.pane.%4").waitForExistence(timeout: 3),
            "the logs window isn't shown: \(app.buttons["terminal.navigation.title"].label), chip \(chip.exists), calls \(recordedControlCalls())"
        )
        XCTAssertTrue(chip.waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.buttons["terminal.navigation.title"].label.hasSuffix("logs"), app.buttons["terminal.navigation.title"].label)
        XCTAssertEqual(terminal.frame, viewportWithChip, "the chip came and went, and the terminal resized with it")
    }

    /// The chip is in the dock, and at the drawer's top while the drawer is up; the terminal keeps its size
    /// throughout, and a tap in the drawer docks it and shows where the agent acts.
    func testOffscreenChipShowsInTheDrawerWithoutResizingTheTerminal() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 20000, autoSend: "read the logs",
            controlReplies: Self.readPaneReply, tmuxWindows: Self.activityWindows
        )
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(element("agent.activity-chip").waitForExistence(timeout: 4), "calls: \(recordedControlCalls())")
        let terminal = app.otherElements["terminal.screen"]
        let viewport = terminal.frame

        // Up by a swipe, which a tap on the chip in the dock would not be.
        dock.swipeUp()
        let drawer = element("agent.drawer")
        let chip = drawer.buttons["agent.activity-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 4))
        XCTAssertTrue(chip.label.contains("Agent is reading pane %4 in 3:logs"), chip.label)
        XCTAssertEqual(terminal.frame, viewport, "the drawer's chip resized the terminal")

        chip.tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "the jump didn't dock the drawer")
        XCTAssertTrue(waitForRecordedControlCall(prefix: "focusPane(%4)", timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertTrue(element("agent.highlight.pane.%4").waitForExistence(timeout: 3))
        XCTAssertTrue(element("agent.activity-chip").waitForNonExistence(timeout: 2))
        XCTAssertEqual(terminal.frame, viewport, "the chip went, and the terminal resized")
    }

    // MARK: Home

    /// Whether a terminal is in front: one kept behind Home is in the tree but can't be tapped.
    private var terminalIsInFront: Bool {
        let key = app.buttons["terminal.toolbar-key.0"]
        return key.exists && key.isHittable
    }

    /// Types to the agent from Home's Ask bar.
    private func askFromHome(_ text: String) {
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboardFocus(field, true, timeout: 3), "the composer didn't take the keyboard")
        field.typeText(text)
        app.buttons["agent.composer.send"].tap()
    }

    func testAgentOpensSessionFromHome() {
        // The seeded server's session attaches once opened.
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        launchWithAgentScript("open-session-from-home", seedServer: true, opensTerminal: false)
        app.buttons["agent.ask-bar.text"].tap()
        let field = app.textViews["agent.composer.field"]
        // Generous caps: opening the session and docking the conversation have taken seconds on a busy runner.
        XCTAssertTrue(waitForKeyboardFocus(field, true, timeout: 5), "the composer didn't take the keyboard")
        field.typeText("open my ui-test session")
        app.buttons["agent.composer.send"].tap()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["agent.dock"].waitForExistence(timeout: 8), "the conversation didn't dock in the terminal")
        XCTAssertFalse(element("agent.drawer").exists, "the drawer stayed up over the terminal")
    }

    /// While the agent opens a session, its Home row says so, and the call's card above the Ask bar reads
    /// `open_session · connecting`.
    func testHomeRowShowsOpeningWhileTheAgentOpensIt() {
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        // The open stays running long enough for every check below, two drags on iOS 18 included, on a slow runner.
        launchWithAgentScript(
            "open-session-from-home", opensTerminal: false, recordControl: true,
            controlReplies: ["openSession": [String: Any]()], controlReplyDelayMs: 30000
        )
        askFromHome("open my ui-test session")
        XCTAssertTrue(waitForRecordedControlCall(prefix: "openSession(UI Test Server, ui-test)", timeout: 3))

        let row = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(row.waitForValue("Opening", timeout: 3), "row value: \(String(describing: row.value))")
        XCTAssertTrue(row.label.contains("\u{00B7} opening\u{2026}"), row.label)
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "connecting", timeout: 2))

        // Down to the Ask bar, where the call's card sits above it. The composer still has the keyboard: on iOS 18
        // the first drag drops it and keeps the drawer, and the next one closes it.
        let drawer = element("agent.drawer")
        let dragAllTheWayDown = {
            drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
                .press(forDuration: 0.05, thenDragTo: self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        }
        dragAllTheWayDown()
        if #unavailable(iOS 26), !drawer.waitForNonExistence(timeout: 1) {
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the first drag left the keyboard up")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            dragAllTheWayDown()
        }
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3))
        let card = element("agent.ask-bar.tool")
        XCTAssertTrue(card.waitForExistence(timeout: 2))
        XCTAssertEqual(card.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Open session")).firstMatch.exists, true)
        XCTAssertTrue(card.staticTexts["agent.tool.t1.status"].label == "connecting")

        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 35))
    }

    /// An open that fails (no such server) never outlines a row.
    func testNoHighlightWhenOpenFails() {
        launchWithAgentScript("open-session-fails-from-home", opensTerminal: false)
        askFromHome("open my ui-test session")
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "failed", timeout: 5))
        let row = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(row.exists)
        XCTAssertNotEqual(row.value as? String, "Opening")
        XCTAssertFalse(row.label.contains("Opening"), row.label)
        XCTAssertFalse(app.otherElements["terminal.screen"].exists)
    }

    /// With no servers, the bar still works: the agent lists none.
    func testAskBarWorksWithEmptyLibrary() {
        launchWithAgentScript("list-servers-from-home", seedServer: false, recordControl: true)
        XCTAssertTrue(app.buttons["library.empty.add-server"].waitForExistence(timeout: 5))
        askFromHome("what servers do I have?")
        XCTAssertTrue(waitForRecordedControlCall(prefix: "servers()", timeout: 3), "calls: \(recordedControlCalls())")
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "done", timeout: 3))
        XCTAssertTrue(app.staticTexts["You haven't added any servers yet."].waitForExistence(timeout: 3))
    }

    /// Opening a session whose password went missing brings the drawer down and the connection setup up.
    func testOpenSessionNeedingPasswordShowsSetupSheet() {
        app.launchEnvironment["VOICEMUX_UI_TEST_CREDENTIAL_LOST_AFTER_DISCOVERY"] = "1"
        launchWithAgentScript("open-session-from-home", opensTerminal: false)
        askFromHome("open my ui-test session")

        let password = app.secureTextFields["connection.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 8), "the connection setup sheet didn't come up")
        XCTAssertFalse(element("agent.drawer").exists, "the drawer is still up over the setup sheet")
        XCTAssertFalse(app.otherElements["terminal.screen"].exists)
    }

    /// Home stays usable above the drawer at its medium height, and an alert Home presents from there (here,
    /// the server delete confirmation) shows at once: the drawer goes down to the Ask bar for it and stays
    /// down after, and the alert's choices still act.
    func testHomeAlertShowsAtOnceOverTheDrawer() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let row = app.descendants(matching: .any)["library.server.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        bar.tap()
        let drawer = element("agent.drawer")
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        bringDrawerToMedium(drawer, below: row)

        // Cancel: the drawer stays down, and the confirmation can come again.
        row.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        XCTAssertTrue(drawer.exists, "the swipe took the drawer down")
        delete.tap()
        let alert = app.alerts["Delete \u{201C}UI Test Server\u{201D}?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 1), "the delete confirmation didn't show at once")
        XCTAssertFalse(drawer.exists, "the drawer stayed up over the alert")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 2))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(drawer.exists, "the drawer came back unasked")
        // The conversation is live, so the bar spans the row with its status again.
        let statusBar = app.otherElements["agent.ask-bar"]
        XCTAssertTrue(statusBar.isHittable)
        XCTAssertTrue(row.exists)

        // Up again, then Delete: the server goes.
        statusBar.tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        bringDrawerToMedium(drawer, below: row)
        row.swipeLeft()
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 1), "the delete confirmation didn't show the second time")
        alert.buttons["Delete"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "the server wasn't deleted")
        XCTAssertFalse(transportLog().contains("end"), "the alert ended the conversation")
    }

    /// With the composer's keyboard up the drawer stands at its large height; dragging its top to the middle of the
    /// screen leaves it at medium, on iOS 18 as on 26, and doesn't close it to the Ask bar.
    func testDraggingTheTypingDrawerToTheMiddleLeavesItAtMedium() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let drawer = element("agent.drawer")
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the composer's keyboard didn't come up")
        continuePastKeyboardTutorial()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let height = app.frame.height
        XCTAssertLessThan(drawer.frame.minY, height * 0.45, "the typing drawer isn't at its large height: \(drawer.frame)")

        drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        add(XCTAttachment(screenshot: app.screenshot()))
        XCTAssertTrue(drawer.exists, "the drag closed the drawer")
        XCTAssertTrue(bar.waitForNonExistence(timeout: 1), "the drawer went down to the Ask bar")
        XCTAssertGreaterThan(drawer.frame.minY, height * 0.3, "the drawer stayed large: \(drawer.frame)")
        XCTAssertLessThan(drawer.frame.minY, height * 0.7, "the drawer isn't at medium: \(drawer.frame)")
    }

    /// With the composer's keyboard up, dragging the drawer's top all the way down closes it to the Ask bar on iOS
    /// 26. On iOS 18, which can't tell that drag from one released partway, the first drag drops the keyboard and
    /// keeps the drawer, and the next one closes it.
    func testDraggingTheTypingDrawerAllTheWayDownClosesIt() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let drawer = element("agent.drawer")
        XCTAssertTrue(drawer.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the composer's keyboard didn't come up")
        continuePastKeyboardTutorial()
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let dragAllTheWayDown = {
            drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
                .press(forDuration: 0.05, thenDragTo: self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        }
        dragAllTheWayDown()
        if #unavailable(iOS 26) {
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the first drag left the keyboard up")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(drawer.exists, "the first drag closed the drawer while typing")
            dragAllTheWayDown()
        }
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "a drag all the way down left the drawer up")
        XCTAssertTrue(app.descendants(matching: .any)["agent.ask-bar"].firstMatch.waitForExistence(timeout: 3))
    }

    /// With a software keyboard the composer lifts the drawer to its large height; dragging it to the middle
    /// drops the keyboard and leaves the drawer at medium, with `row` above it.
    private func bringDrawerToMedium(_ drawer: XCUIElement, below row: XCUIElement) {
        continuePastKeyboardTutorial()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        if drawer.frame.minY <= row.frame.maxY {
            drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertTrue(drawer.exists, "the drawer went down")
        XCTAssertLessThan(row.frame.maxY, drawer.frame.minY, "row \(row.frame) drawer \(drawer.frame)")
    }

    /// With no agent set up, the orb says so, and iOS never asks for the microphone for a conversation that
    /// can't start.
    func testOrbWithNoAgentSaysSetUpWithoutAskingForTheMicrophone() {
        app.resetAuthorizationStatus(for: .microphone)
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()
        let voice = app.buttons["agent.ask-bar.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()

        XCTAssertTrue(
            app.staticTexts["Set up the agent in Settings first."].waitForExistence(timeout: 3),
            "the orb didn't say the agent isn't set up"
        )
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 2), "iOS asked for the microphone")
    }

    /// With no agent set up, the drawer says so, and its button opens Settings at the agent's section.
    func testDrawerWithNoAgentOffersTheAgentSettings() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()

        let open = app.buttons["agent.setup.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 3), "the drawer has no set-up hint")
        XCTAssertEqual(open.label, "Agent Settings")
        open.tap()
        let agentID = app.textFields["agent.settings.agent-id"]
        XCTAssertTrue(agentID.waitForExistence(timeout: 5), "Settings didn't open at the agent's section")
        XCTAssertTrue(agentID.isHittable, "the agent's section is off screen")
        XCTAssertFalse(app.otherElements["agent.drawer"].exists, "the drawer stayed up")
    }

    /// With no agent set up, Send says why it can't send, and the typed text stays.
    func testDrawerSendWithNoAgentSaysSetUpAndKeepsTheText() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("hello")
        app.buttons["agent.composer.send"].tap()

        // The cue sits on the banner's button, which reports a value to the tests; it stays up about a second.
        let open = app.buttons["agent.setup.open"]
        let cue = "Send needs the agent set up"
        XCTAssertTrue(waitUntil(3) { open.value as? String == cue }, "Send didn't point at the banner")
        XCTAssertTrue(app.otherElements["agent.setup"].exists, "the set-up banner went")
        XCTAssertFalse(app.staticTexts["agent.drawer.status"].exists, "the drawer said it twice")
        XCTAssertEqual(field.value as? String, "hello", "the typed text went")

        XCTAssertTrue(waitUntil(8) { open.value as? String != cue }, "the cue never cleared")
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    /// With no agent set up, the voice screen says so with a button to the agent's settings, as the drawer does.
    func testVoiceScreenWithNoAgentOffersTheAgentSettings() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()
        let orb = app.buttons["agent.ask-bar.voice"]
        XCTAssertTrue(orb.waitForExistence(timeout: 5))
        orb.tap()

        let open = app.buttons["agent.voice.setup.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), "the voice screen has no way to set the agent up")
        XCTAssertEqual(open.label, "Agent Settings")
        XCTAssertTrue(open.isHittable)
        open.tap()
        let agentID = app.textFields["agent.settings.agent-id"]
        XCTAssertTrue(agentID.waitForExistence(timeout: 5), "Settings didn't open at the agent's section")
        XCTAssertTrue(agentID.isHittable, "the agent's section is off screen")
        XCTAssertFalse(app.otherElements["agent.voice"].exists, "the voice screen stayed up")
    }

    /// With an agent set up, the drawer has no set-up hint.
    func testDrawerWithAnAgentHasNoSetUpHint() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        XCTAssertTrue(app.otherElements["agent.drawer"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["agent.setup.open"].exists)
    }

    /// The orb on the Ask bar starts voice mode.
    func testAskBarOrbStartsVoiceMode() {
        launchWithAgentScript("voice-captions", opensTerminal: false, recordControl: true, controlReplies: Self.readPaneReply)
        let voice = app.buttons["agent.ask-bar.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 3), "transport log: \(transportLog())")
        XCTAssertFalse(transportLog().contains("start(text)"))
    }
}
