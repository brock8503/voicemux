import XCTest

/// Scripted end-to-end journeys. Each crosses several features and checks both what the user sees and what
/// the app did: the app-control calls (`recordedControlCalls()`) and the transport's calls (`transportLog()`).
/// The agent replays bundled scripts and the server is simulated, so nothing reaches ElevenLabs or SSH.
final class AgentE2ETests: AgentUITestCase {
    /// For a screen to come up: a terminal opening, the drawer or voice screen coming and going.
    private let navigation: TimeInterval = 8
    /// For what changes inside the drawer or dock once it is up.
    private let inDrawer: TimeInterval = 3

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private var dock: XCUIElement { app.buttons["agent.dock"] }
    private var drawer: XCUIElement { element("agent.drawer") }

    // MARK: J1

    func testJ1OpenSessionFromHomeThenAskAboutIt() {
        // The seeded server's session attaches once opened.
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        launchWithAgentScript("open-session-from-home", opensTerminal: false, recordControl: true)
        askFromHome("open my ui-test session")

        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: navigation), "the terminal didn't open")
        XCTAssertTrue(dock.waitForExistence(timeout: navigation), "the conversation didn't dock in the terminal")
        XCTAssertFalse(drawer.exists, "the drawer stayed up over the terminal")
        XCTAssertTrue(
            waitForRecordedControlCall(prefix: "openSession(UI Test Server, ui-test)", timeout: inDrawer),
            "calls: \(recordedControlCalls())"
        )
        XCTAssertTrue(
            waitForTransportLog(containing: "context:User switched to session ui-test on UI Test Server", timeout: navigation),
            "transport log: \(transportLog())"
        )
    }

    // MARK: J2

    func testJ2ReadPaneAndAnswer() {
        launchWithAgentScript(
            "read-pane-then-answer", recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "Test Case DrainTests failed", "truncated": false]]
        )
        openAgentDrawer()
        triggerScriptedText("why did the tests fail")

        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "done", timeout: inDrawer))
        let answer = agentBubbles.firstMatch
        XCTAssertTrue(answer.waitForLabel(containing: "DrainTests", timeout: inDrawer), answer.debugDescription)
        XCTAssertTrue(recordedControlCalls().contains("readPane(nil, lines: 40)"), "calls: \(recordedControlCalls())")
    }

    // MARK: J3

    private static var runCommandReply: [String: Any] { [
        "runCommand": ["pane": "%0", "text": "[api] listening on :8080", "truncated": false],
    ] }

    func testJ3ApproveRunsCommand() {
        launchWithAgentScript("run-command-needs-approval", recordControl: true, controlReplies: Self.runCommandReply)
        openAgentDrawer()

        let run = app.buttons["agent.approval.t1.run"]
        XCTAssertTrue(run.waitForExistence(timeout: inDrawer))
        XCTAssertTrue(element("agent.highlight").waitForExistence(timeout: inDrawer), "the pane isn't outlined before the tap")
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before approval")

        run.tap()
        XCTAssertTrue(
            waitForRecordedControlCall(prefix: "runCommand(make serve ENV=staging", timeout: inDrawer),
            "calls: \(recordedControlCalls())"
        )
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "done", timeout: inDrawer))
        XCTAssertEqual(recordedControlCalls().filter { $0.hasPrefix("runCommand") }.count, 1)
    }

    // MARK: J4

    func testJ4DenyAndTypeFreely() {
        launchWithAgentScript("close-window-approval", recordControl: true, controlReplies: ["typeText": [String: Any]()])
        openAgentDrawer()

        XCTAssertTrue(app.buttons["agent.approval.t1.deny"].waitForExistence(timeout: inDrawer))
        app.buttons["agent.approval.t1.deny"].tap()
        XCTAssertTrue(app.staticTexts["agent.tool.t1.status"].waitForLabel(containing: "denied", timeout: inDrawer))

        letTheAgentTypeFreelyInSettings()
        triggerScriptedText("type make test")

        XCTAssertTrue(waitForRecordedControlCall(prefix: "typeText(make test", timeout: inDrawer), "calls: \(recordedControlCalls())")
        XCTAssertTrue(app.staticTexts["agent.tool.t2.status"].waitForLabel(containing: "done", timeout: inDrawer))
        XCTAssertFalse(element("agent.approval.t2").exists, "a card came up for typing that types freely")
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("closeWindow") }, "calls: \(recordedControlCalls())")
    }

    // MARK: J5

    /// The simulated server lists a second session, `build`; the agent opens it and switches back to
    /// `ui-test`. The conversation and its transcript go with each switch, and the agent is told of each.
    /// The plan's simulated server had one session; `VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS` lists the second.
    func testJ5SwitchSessionsKeepsConversation() {
        app.launchEnvironment["VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS"] = "build"
        // A server that answers what it is asked, so open_session finishes once it has the window indexes.
        launchWithAgentScript(
            "switch-sessions", recordControl: true,
            tmuxWindows: #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        )
        openAgentDrawer()
        triggerScriptedText("open build")

        XCTAssertTrue(
            waitForTransportLog(containing: "context:User switched to session build on UI Test Server", timeout: navigation),
            "transport log: \(transportLog())"
        )
        XCTAssertTrue(recordedControlCalls().contains("openSession(UI Test Server, build)"), "calls: \(recordedControlCalls())")
        showDrawer()
        XCTAssertTrue(
            transcriptText("build is open.").waitForExistence(timeout: inDrawer),
            "transcript: \(element("agent.transcript").debugDescription)"
        )
        triggerScriptedText("switch back")

        XCTAssertTrue(
            waitForTransportLog(containing: "context:User switched to session ui-test on UI Test Server", timeout: navigation),
            "transport log: \(transportLog())"
        )
        XCTAssertTrue(recordedControlCalls().contains("switchSession(ui-test)"), "calls: \(recordedControlCalls())")
        showDrawer()
        // The same transcript, both turns in it, from the one conversation.
        XCTAssertTrue(transcriptText("Back on ui-test.").waitForExistence(timeout: inDrawer))
        XCTAssertTrue(transcriptText("build is open.").exists, "the first turn went with the switch")
        XCTAssertTrue(element("agent.bubble.local-user-1").exists)
        XCTAssertTrue(element("agent.bubble.local-user-2").exists)
        XCTAssertEqual(transportLog().filter { $0.hasPrefix("start(") }, ["start(text)"], "transport log: \(transportLog())")
        XCTAssertFalse(transportLog().contains("end"), "a switch ended the conversation: \(transportLog())")
    }

    // MARK: J6

    func testJ6VoiceModeCaptionsAndApprovalTap() {
        launchWithAgentScript("voice-approval", recordControl: true, controlReplies: Self.runCommandReply)
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: navigation))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: inDrawer), "transport log: \(transportLog())")

        XCTAssertTrue(app.staticTexts["agent.voice.caption"].waitForLabel(containing: "I need your OK", timeout: inDrawer))
        let chip = app.buttons["agent.voice.tool.t1"]
        XCTAssertTrue(chip.waitForLabel(containing: "run_command, needs approval", timeout: inDrawer), chip.label)
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before approval")

        chip.tap()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForNonExistence(timeout: navigation))
        XCTAssertTrue(drawer.waitForExistence(timeout: navigation), "the chip didn't open the drawer")
        let run = app.buttons["agent.approval.t1.run"]
        let shown = NSPredicate { _, _ in run.exists && run.isHittable }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: inDrawer),
            .completed,
            "the drawer didn't open at the card: run \(run.exists) \(run.frame)"
        )
        XCTAssertFalse(recordedControlCalls().contains { $0.hasPrefix("runCommand") }, "ran before the tap")

        run.tap()
        XCTAssertTrue(
            waitForRecordedControlCall(prefix: "runCommand(make serve ENV=staging", timeout: inDrawer),
            "calls: \(recordedControlCalls())"
        )
    }

    // MARK: J7

    func testJ7TransportDropAndRelaunch() {
        // The dock shows why the conversation ended for 4 s from docking, a window a busy runner's queries can
        // miss; this test holds it 12 s and waits that long for the line, then for it to go.
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_ENDED_LINE_MS"] = "12000"
        launchWithAgentScript("transport-drop")
        openAgentDrawer()
        triggerScriptedText("hello")
        XCTAssertTrue(app.buttons["agent.drawer.voice"].waitForValue("ended", timeout: inDrawer))

        dockDrawer()
        // The dock says why, for `AgentSession.endedLineDuration`, then goes.
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Connection lost", timeout: 12))
        // Then the bar is back to its placeholder, as on Home, ready for a new conversation.
        XCTAssertTrue(element("agent.dock.placeholder").waitForExistence(timeout: 20), "the end line outlived the failed conversation")

        startAgentDocked()
        XCTAssertTrue(dock.waitForExistence(timeout: navigation))
        // A new transport's log starts afresh: the failed conversation's send isn't in it.
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: inDrawer), "transport log: \(transportLog())")
        // Context updates (the style instruction first) aside, it holds only the new start.
        XCTAssertEqual(transportLog().filter { !$0.hasPrefix("context:") }, ["start(text)"], "\(transportLog())")
        XCTAssertTrue(app.staticTexts["agent.dock.line"].exists)
        XCTAssertFalse(app.staticTexts["agent.dock.line"].label.contains("Connection lost"), app.staticTexts["agent.dock.line"].label)
    }

    // MARK: J8

    func testJ8BackgroundEndsTextConversation() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        XCTAssertTrue(dock.waitForExistence(timeout: navigation))
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: inDrawer), "transport log: \(transportLog())")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: navigation) || app.wait(for: .runningBackgroundSuspended, timeout: 1))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: navigation))

        // Ended in the background, and hidden at once, so no end line flashes on return.
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: navigation), "transport log: \(transportLog())")
        XCTAssertTrue(element("agent.dock.placeholder").waitForExistence(timeout: navigation), "the bar came back with the ended conversation")
        XCTAssertFalse(element("agent.launch.live-dot").exists, "the launch button still shows a live conversation")

        startAgentDocked()
        XCTAssertTrue(dock.waitForExistence(timeout: navigation))
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: inDrawer))
        XCTAssertEqual(transportLog().filter { !$0.hasPrefix("context:") }, ["start(text)"], "no new conversation")
    }

    // MARK: J9

    func testJ9DraculaThemeAgentUI() {
        launchWithAgentScript("echo", opensTerminal: false)
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: navigation))
        settings.tap()
        // The theme sits below Settings' setup rows and Font, off screen, where the form hasn't made it yet.
        XCTAssertTrue(settingsForm.waitForExistence(timeout: navigation))
        let dracula = app.buttons["Dracula"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(dracula) }, "no Dracula theme in Settings")
        dracula.tap()
        XCTAssertTrue(app.staticTexts["Dracula"].firstMatch.waitForExistence(timeout: inDrawer))
        app.navigationBars.buttons.firstMatch.tap()

        let session = element("library.session.resume")
        XCTAssertTrue(session.waitForExistence(timeout: navigation))
        session.tap()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitForExistence(timeout: navigation))
        openAgentDrawer()
        triggerScriptedText("hello")
        XCTAssertTrue(agentBubbles.firstMatch.waitForLabel(containing: "echo: hello", timeout: inDrawer))
        XCTAssertTrue(drawer.exists)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "agent-drawer-dracula"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: J10

    /// `window-0` with panes %0 and %1 side by side, on screen, and `3:logs` with pane %4 behind it.
    private static let activityWindows = #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    /// With the drawer down, one turn reads the focused pane, types in it, opens a window and reads a pane in
    /// a window not on screen. Each call is held 12 s, so each outline is seen while its call runs: the holds
    /// start as the calls do, and on a busy simulator the checks of the first have taken over 5 s. A wait for
    /// what follows a held call allows for the hold.
    func testJ10ActionsAreHighlightedWhileTheyRun() {
        let hold: TimeInterval = 12
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 5000, autoSend: "walk me through it all",
            controlReplies: [
                "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false],
                "typeText": [String: Any](),
            ],
            controlReplyDelayMs: Int(hold * 1000), typeFreely: true, tmuxWindows: Self.activityWindows
        )
        startAgentDocked()
        XCTAssertTrue(dock.waitForExistence(timeout: navigation))
        let line = app.staticTexts["agent.dock.line"]

        // Reading the focused pane, before the answer.
        let focused = element("agent.highlight.pane.%0")
        XCTAssertTrue(focused.waitForExistence(timeout: navigation), "calls: \(recordedControlCalls())")
        XCTAssertEqual(focused.value as? String, "reading")
        XCTAssertFalse(line.label.contains("Your shell is at a prompt."), "the answer came before the outline: \(line.label)")
        XCTAssertTrue(recordedControlCalls().contains { $0.hasPrefix("readPane(%0,") }, "calls: \(recordedControlCalls())")

        // Typing in it.
        XCTAssertTrue(element("agent.typing-indicator").waitForExistence(timeout: hold + navigation), "calls: \(recordedControlCalls())")
        XCTAssertTrue(focused.waitForValue("typing", timeout: inDrawer), "outline: \(String(describing: focused.value))")
        XCTAssertTrue(
            recordedControlCalls().contains { $0.hasPrefix("typeText(make test") && $0.hasSuffix("pane: %0)") },
            "calls: \(recordedControlCalls())"
        )

        // The new window's tab: the third window, at index 4 after 0 and 3.
        let tab = element("agent.highlight.window.4")
        XCTAssertTrue(tab.waitForExistence(timeout: hold + navigation), "calls: \(recordedControlCalls())")
        XCTAssertEqual(tab.value as? String, "new window")
        XCTAssertTrue(recordedControlCalls().contains("newWindow(name: tests)"), "calls: \(recordedControlCalls())")

        // A pane in a window not on screen is named in the chip, not outlined.
        let chip = app.buttons["agent.activity-chip"]
        XCTAssertTrue(chip.waitForLabel(containing: "Agent is reading pane %4 in 3:logs", timeout: navigation), chip.label)
        XCTAssertFalse(element("agent.highlight.pane.%4").exists, "a pane not on screen is outlined")
        XCTAssertTrue(recordedControlCalls().contains { $0.hasPrefix("readPane(%4,") }, "calls: \(recordedControlCalls())")

        // Every outlined or named pane is one a recorded call acted on.
        let calls = recordedControlCalls()
        for pane in ["%0", "%4"] {
            XCTAssertTrue(calls.contains { $0.contains("(\(pane),") || $0.hasSuffix("pane: \(pane))") }, "no call on \(pane): \(calls)")
        }

        XCTAssertTrue(line.waitForLabel(containing: "The logs are quiet.", timeout: hold + navigation), line.label)
        // Up by a swipe: a tap could land on the chip in the dock, which jumps to the logs window instead.
        dock.swipeUp()
        XCTAssertTrue(drawer.waitForExistence(timeout: navigation))
        XCTAssertTrue(transcriptText("The logs are quiet.").waitForExistence(timeout: inDrawer))
    }

    // MARK: - Helpers

    private var agentBubbles: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.script-agent"))
    }

    /// The agent's bubble in the transcript that says `text`.
    private func transcriptText(_ text: String) -> XCUIElement {
        element("agent.transcript").descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "agent.bubble.script-agent", text))
            .firstMatch
    }

    /// Types to the agent from Home's Ask bar.
    private func askFromHome(_ text: String) {
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: navigation))
        bar.tap()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: navigation))
        let focused = NSPredicate { _, _ in field.value(forKey: "hasKeyboardFocus") as? Bool ?? false }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: inDrawer),
            .completed,
            "the composer didn't take the keyboard"
        )
        field.typeText(text)
        app.buttons["agent.composer.send"].tap()
    }

    /// Brings the drawer up from the dock, unless it is up already.
    private func showDrawer() {
        guard !drawer.exists else { return }
        XCTAssertTrue(dock.waitForExistence(timeout: navigation), "no dock to open the drawer from")
        dock.tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: navigation))
    }

    /// Docks the drawer with a tap on the terminal above it. While the composer has the keyboard (it keeps it
    /// after a conversation ends), the drawer rides up over that part of the terminal, so a swipe down hides the
    /// keyboard first, as it does for the user.
    private func dockDrawer() {
        if app.keyboards.firstMatch.exists {
            drawer.swipeDown()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: navigation), "the swipe didn't hide the keyboard")
        }
        app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: navigation), "the tap on the terminal didn't dock the drawer")
    }
}
