import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests about the conversation, the dock and the drawer (AgentUITests,
/// AgentE2ETests). Each names its original; a tap becomes the call the view makes for it.
@MainActor
final class ConversationJourneyTests: XCTestCase {
    private func agentTexts(_ journey: AgentJourney) -> [String] {
        journey.model.agent.transcript.compactMap { if case .agent(_, let text, _) = $0 { text } else { nil } }
    }

    private func userTexts(_ journey: AgentJourney) -> [String] {
        journey.model.agent.transcript.compactMap { if case .user(_, let text) = $0 { text } else { nil } }
    }

    /// Replaces the retired UI test AgentUITests.testHarnessLaunchesScriptedAgent: the scripted agent is in place and
    /// nothing starts on its own.
    func testHarnessLaunchesScriptedAgent() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        XCTAssertNil(journey.transport, "a conversation started on its own")
        XCTAssertEqual(journey.model.agent.phase, .idle)
    }

    /// Replaces the retired UI test AgentUITests.testLaunchButtonStartsScriptedConversation: tapping the bar starts a
    /// text conversation, docked.
    func testLaunchButtonStartsScriptedConversation() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        AgentDockView.activate(session: journey.model.agent, summary: journey.dock, launchesDocked: true)
        let started = await journey.waitUntil { journey.transport?.log.contains("start(text)") == true }
        XCTAssertTrue(started, "log: \(journey.transport?.log ?? [])")
        XCTAssertEqual(journey.model.agent.presentation, .docked)
    }

    /// Replaces the retired UI test AgentUITests.testTappingTheWaitingBarOpensTheDrawerToType: before any conversation,
    /// tapping the bar starts a text one in the drawer and asks for the keyboard. (The keyboard taking focus is the UI
    /// test's.)
    func testTappingTheWaitingBarOpensTheDrawerToType() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        XCTAssertTrue(AgentDockView.showsPlaceholder(phase: journey.model.agent.phase, presentation: journey.model.agent.presentation))
        AgentDockView.activate(session: journey.model.agent, summary: journey.dock, launchesDocked: false)
        XCTAssertTrue(journey.model.agent.composerFocusRequested)
        let started = await journey.waitUntil { journey.transport?.log.contains("start(text)") == true }
        XCTAssertTrue(started, "log: \(journey.transport?.log ?? [])")
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
    }

    /// Replaces the retired UI test AgentUITests.testDockShowsToolCaptionThenAnswer: while read_pane runs the bar says
    /// so and "Working", then shows the answer and what the tool read.
    func testDockShowsToolCaptionThenAnswer() async throws {
        let journey = try await makeAgentJourney(
            script: "read-pane-on-start",
            // Long enough for a loaded runner to see the call running; the original holds it four seconds.
            environment: ["VOICEMUX_UI_TEST_AGENT_CONTROL_REPLY_DELAY_MS": "1000"],
            controlReplies: ["readPane": ["pane": "%0", "text": "Test Case DrainTests failed", "truncated": false]]
        )
        await journey.openSession()
        Task { await journey.launch() }
        let running = await journey.waitUntil { journey.dock.caption?.contains("Reading pane") == true }
        XCTAssertTrue(running, "caption: \(String(describing: journey.dock.caption))")
        XCTAssertTrue(journey.dock.line.contains("Working"), journey.dock.line)
        // The record shows running before the router has the call, so the recorded call may come a moment later.
        let recorded = await journey.waitUntil { journey.controlCalls.contains { $0.hasPrefix("readPane(") } }
        XCTAssertTrue(recorded, "calls: \(journey.controlCalls)")

        let answered = await journey.waitUntil { journey.dock.line.contains("DrainTests") }
        XCTAssertTrue(answered, "line: \(journey.dock.line)")
        XCTAssertTrue(journey.dock.caption?.contains("· lines: 40") == true, "caption: \(String(describing: journey.dock.caption))")
    }

    /// Replaces the retired UI test AgentUITests.testDockPersistsAcrossSessionSwitch: going Home and back to the
    /// session keeps the conversation.
    func testDockPersistsAcrossSessionSwitch() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        await journey.launch()
        let wentLive = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(journey.model.agent.phase)")

        await journey.model.showLibrary()
        journey.model.showActiveSession(journey.workspace.id)

        XCTAssertTrue(AgentDockView.isShown(phase: journey.model.agent.phase, presentation: journey.model.agent.presentation))
        XCTAssertFalse(journey.transport?.log.contains("end") == true, "the conversation ended: \(journey.transport?.log ?? [])")
    }

    /// Replaces the retired UI test AgentUITests.testStreamingAgentTextUpdatesSingleBubble: a streamed reply fills one
    /// bubble, under one of the user's.
    func testStreamingAgentTextUpdatesSingleBubble() async throws {
        let journey = try await makeAgentJourney(script: "stream-on-text")
        await journey.openSession()
        await journey.launch()
        await journey.model.agent.send("what failed")
        let final = await journey.waitUntil {
            self.agentTexts(journey).last?.contains("Looking at the pane now: DrainTests failed.") == true
        }
        XCTAssertTrue(final, "agent: \(agentTexts(journey))")
        XCTAssertEqual(agentTexts(journey).count, 1, "\(agentTexts(journey))")
        XCTAssertEqual(userTexts(journey).count, 1, "\(userTexts(journey))")
    }

    /// Once the conversation fails, a message from the drawer starts a new one in text and goes in it (the twin of
    /// the retired AgentUITests.testComposerStaysUsableWhenNotLive, now AgentDrawerComposerAppTests in process).
    func testSendingAfterAFailureStartsANewConversation() async throws {
        let journey = try await makeAgentJourney(script: "fail-on-text")
        await journey.openSession()
        await journey.launch()
        let wentLive = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(journey.model.agent.phase)")
        await journey.model.agent.send("boom")
        let stopped = await journey.waitUntil {
            if case .ended = journey.model.agent.phase { return true }
            if case .failed = journey.model.agent.phase { return true }
            return false
        }
        XCTAssertTrue(stopped, "phase: \(journey.model.agent.phase)")

        await journey.model.agent.sendStartingConversation("again")
        let live = await journey.waitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(live, "phase: \(journey.model.agent.phase)")
        XCTAssertEqual(journey.model.agent.mode, .text)
        let sent = await journey.waitUntil { userTexts(journey).contains("again") }
        XCTAssertTrue(sent, "\(userTexts(journey))")
    }

    /// Replaces the retired UI test AgentE2ETests.testJ2ReadPaneAndAnswer: the agent reads the pane and answers from
    /// it.
    func testJ2ReadPaneAndAnswer() async throws {
        let journey = try await makeAgentJourney(
            script: "read-pane-then-answer",
            controlReplies: ["readPane": ["pane": "%0", "text": "Test Case DrainTests failed", "truncated": false]]
        )
        await journey.openSession()
        await journey.launch()
        await journey.model.agent.send("why did the tests fail")
        let done = await journey.waitUntil { journey.toolStatus("t1")?.contains("done") == true }
        XCTAssertTrue(done, "status: \(String(describing: journey.toolStatus("t1")))")
        let answered = await journey.waitUntil { self.agentTexts(journey).contains { $0.contains("DrainTests") } }
        XCTAssertTrue(answered, "agent: \(agentTexts(journey))")
        XCTAssertTrue(journey.controlCalls.contains("readPane(nil, lines: 40)"), "calls: \(journey.controlCalls)")
    }

    /// Replaces the retired UI test AgentE2ETests.testJ5SwitchSessionsKeepsConversation: the agent opens another
    /// session and switches back, the agent is told each time, and the one conversation keeps both turns.
    func testJ5SwitchSessionsKeepsConversation() async throws {
        let journey = try await makeAgentJourney(
            script: "switch-sessions", windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])], extraSessions: ["build"]
        )
        await journey.openSession()
        await journey.launch()
        await journey.model.agent.send("open build")
        let opened = await journey.waitUntil {
            journey.transport?.contextUpdates.contains { $0.hasPrefix("User switched to session build on UI Test Server") } == true
        }
        XCTAssertTrue(opened, "context: \(journey.transport?.contextUpdates ?? []); calls: \(journey.controlCalls)")
        XCTAssertTrue(journey.controlCalls.contains("openSession(UI Test Server, build)"), "calls: \(journey.controlCalls)")
        let said = await journey.waitUntil { self.agentTexts(journey).contains("build is open.") }
        XCTAssertTrue(said, "agent: \(agentTexts(journey))")

        await journey.model.agent.send("switch back")
        let back = await journey.waitUntil {
            journey.transport?.contextUpdates.contains { $0.hasPrefix("User switched to session ui-test on UI Test Server") } == true
        }
        XCTAssertTrue(back, "context: \(journey.transport?.contextUpdates ?? []); calls: \(journey.controlCalls)")
        XCTAssertTrue(journey.controlCalls.contains("switchSession(ui-test)"), "calls: \(journey.controlCalls)")
        let both = await journey.waitUntil { self.agentTexts(journey).contains("Back on ui-test.") }
        XCTAssertTrue(both, "agent: \(agentTexts(journey))")
        XCTAssertTrue(agentTexts(journey).contains("build is open."), "the conversation lost its first turn")
        XCTAssertEqual(journey.model.agent.transcript.filter { if case .divider = $0 { true } else { false } }.count, 0)
    }

    /// Replaces the retired UI test AgentE2ETests.testJ7TransportDropAndRelaunch: a dropped connection ends the
    /// conversation, the bar says why, and a new conversation starts on a fresh transport. (The end line's four seconds
    /// are pinned by AgentSessionTests.testTheEndLineLastsFourSecondsUnlessAUITestAsksForLonger.)
    func testJ7TransportDropAndRelaunch() async throws {
        let journey = try await makeAgentJourney(script: "transport-drop")
        await journey.openSession()
        await journey.launch(presentation: .expanded)
        await journey.model.agent.send("hello")
        let ended = await journey.waitUntil { journey.model.agent.phase != .live }
        XCTAssertTrue(ended, "phase: \(journey.model.agent.phase)")

        journey.model.agent.presentation = .docked
        XCTAssertTrue(journey.dock.line.contains("Connection lost"), journey.dock.line)
        // What the end line's timer does after `AgentSession.endedLineDuration`: the bar goes back to its placeholder.
        journey.model.agent.presentation = .hidden
        XCTAssertTrue(AgentDockView.showsPlaceholder(phase: journey.model.agent.phase, presentation: journey.model.agent.presentation))

        AgentDockView.activate(session: journey.model.agent, summary: journey.dock, launchesDocked: true)
        let restarted = await journey.waitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(restarted, "phase: \(journey.model.agent.phase)")
        let fresh = try XCTUnwrap(journey.transports.last)
        _ = await journey.waitUntil { fresh.log.count == 2 }
        XCTAssertEqual(fresh.log, ["start(text)", "context:\(AgentStyleInstruction.text)"])
        XCTAssertFalse(journey.dock.line.contains("Connection lost"), journey.dock.line)
    }
}
