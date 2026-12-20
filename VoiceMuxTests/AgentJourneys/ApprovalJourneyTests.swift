import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests about approvals and tool calls (AgentUITests, AgentE2ETests). Each names its
/// original; tapping a button becomes the call that button makes.
@MainActor
final class ApprovalJourneyTests: XCTestCase {
    private static let runCommandReply: [String: Any] = [
        "runCommand": ["pane": "%0", "text": "[api] listening on :8080", "truncated": false],
    ]

    private func pending(_ journey: AgentJourney, _ id: String, file: StaticString = #filePath, line: UInt = #line)
        async throws -> AgentApprovalRequest {
        let found = await journey.waitUntil { journey.model.approvals.pending.contains { $0.id == id } }
        XCTAssertTrue(found, "no approval for \(id); status: \(String(describing: journey.toolStatus(id)))", file: file, line: line)
        return try XCTUnwrap(journey.model.approvals.pending.first { $0.id == id }, file: file, line: line)
    }

    /// Replaces the retired UI test AgentUITests.testHarnessRecordsControlCalls: a conversation starts and no tool has
    /// asked anything yet.
    func testHarnessRecordsControlCalls() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        await journey.launch()
        XCTAssertTrue(journey.transport?.log.contains("start(text)") == true, "log: \(journey.transport?.log ?? [])")
        XCTAssertEqual(journey.controlCalls, [])
    }

    /// Replaces the retired UI test AgentUITests.testApproveRunsTheCommand: the card shows the command and where it
    /// runs, outlines the pane, and runs it once on Run.
    func testApproveRunsTheCommand() async throws {
        let journey = try await makeAgentJourney(script: "run-command-needs-approval", controlReplies: Self.runCommandReply)
        await journey.openSession()
        await journey.launch()
        let request = try await pending(journey, "t1")
        XCTAssertTrue(journey.dock.line.contains("Tap to review"), journey.dock.line)
        XCTAssertEqual(journey.model.approvalCoordinator.dockApprovals.reviewTargetID, "t1")

        let card = try XCTUnwrap(journey.card("t1"))
        XCTAssertEqual(card.title, "Run a command")
        XCTAssertEqual(card.detail, "make serve ENV=staging")
        XCTAssertEqual(card.location, "in window-0 · ~")
        XCTAssertEqual(card.runLabel, "Run: make serve ENV=staging")
        let outlined = await journey.waitUntil { journey.isHighlighting }
        XCTAssertTrue(outlined, "the pane isn't outlined")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("runCommand") }, "ran before approval")

        await journey.model.approvalCoordinator.approve(AgentApprovalCoordinator.Expected(request))
        let ran = await journey.waitUntil { journey.toolStatus("t1")?.contains("done") == true }
        XCTAssertTrue(ran, "status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertEqual(journey.controlCalls.filter { $0.hasPrefix("runCommand(make serve ENV=staging") }.count, 1, "\(journey.controlCalls)")
        let unlit = await journey.waitUntil { !journey.isHighlighting }
        XCTAssertTrue(unlit, "the outline outlived the approval")
    }

    /// Replaces the retired UI test AgentUITests.testDenyNeverRunsAndAgentIsTold: denying the close_window card runs
    /// nothing and tells the agent.
    func testDenyNeverRunsAndAgentIsTold() async throws {
        let journey = try await makeAgentJourney(script: "close-window-approval")
        await journey.openSession()
        await journey.launch()
        let request = try await pending(journey, "t1")
        XCTAssertEqual(journey.card("t1")?.title, "Close window window-0")
        XCTAssertTrue(journey.card("t1")?.runLabel.hasPrefix("Close: ") == true, journey.card("t1")?.runLabel ?? "")
        let outlined = await journey.waitUntil { journey.isHighlighting }
        XCTAssertTrue(outlined, "the window isn't outlined")

        await journey.model.approvalCoordinator.deny(AgentApprovalCoordinator.Expected(request))

        XCTAssertTrue(journey.toolStatus("t1")?.contains("denied") == true, "status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertTrue(journey.transport?.log.contains { $0.hasPrefix("toolResult(t1)") } == true, "log: \(journey.transport?.log ?? [])")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("closeWindow") }, "calls: \(journey.controlCalls)")
        XCTAssertTrue(journey.model.approvals.pending.isEmpty, "the card still waits")
        let record = try XCTUnwrap(journey.model.agent.toolRecord("t1"))
        XCTAssertNil(journey.model.approvalCards.state(for: record), "the drawer would still draw the card")
    }

    /// Replaces the retired UI test AgentUITests.testMCPApprovalRunAnswersTheHostServer: a call the host server holds
    /// gets a card naming the host; Run answers the host server, runs nothing in the app, and outlines nothing.
    func testMCPApprovalRunAnswersTheHostServer() async throws {
        let journey = try await makeAgentJourney(script: "mcp-approval", hostServerName: "mac-mini")
        await journey.openSession()
        await journey.launch()
        let request = try await pending(journey, "mcp:t9")
        XCTAssertTrue(journey.dock.line.contains("Tap to review"), journey.dock.line)
        let card = try XCTUnwrap(journey.card("mcp:t9"))
        XCTAssertEqual(card.title, "Run a command on the host")
        XCTAssertEqual(card.detail, "make deploy")
        XCTAssertEqual(card.location, "in work:1 on mac-mini via host server")
        XCTAssertEqual(card.runLabel, "Run: make deploy")
        XCTAssertFalse(journey.isHighlighting, "an MCP call has no pane to outline")

        await journey.model.approvalCoordinator.approve(AgentApprovalCoordinator.Expected(request))
        XCTAssertTrue(journey.transport?.log.contains("mcpApproval(t9,true)") == true, "log: \(journey.transport?.log ?? [])")
        XCTAssertTrue(journey.toolStatus("mcp:t9")?.contains("running") == true, "status: \(String(describing: journey.toolStatus("mcp:t9")))")
        XCTAssertFalse(journey.transport?.log.contains { $0.hasPrefix("toolResult") } == true)
        XCTAssertTrue(journey.controlCalls.isEmpty, "calls: \(journey.controlCalls)")
    }

    /// Replaces the retired UI test AgentUITests.testTypeFreelyInSettingsSkipsCardForTyping: with type freely on, the
    /// next run_command runs without a card, and the earlier one still waits.
    func testTypeFreelyInSettingsSkipsCardForTyping() async throws {
        let journey = try await makeAgentJourney(script: "run-command-needs-approval", controlReplies: Self.runCommandReply)
        await journey.openSession()
        await journey.launch()
        _ = try await pending(journey, "t1")

        // Settings' switch: TerminalSettingsView's binding writes the setting, which the live conversation follows.
        await journey.model.updateTerminalSettings { $0.agentTypesFreely = true }
        await journey.model.agent.send("again")

        let ran = await journey.waitUntil { journey.toolStatus("t2")?.contains("done") == true }
        XCTAssertTrue(ran, "status: \(String(describing: journey.toolStatus("t2")))")
        XCTAssertTrue(journey.controlCalls.contains { $0.hasPrefix("runCommand(make test") }, "calls: \(journey.controlCalls)")
        XCTAssertNil(journey.card("t2"), "a card came up for a call that types freely")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("runCommand(make serve") }, "the earlier call ran unapproved")
        XCTAssertNotNil(journey.card("t1"), "the waiting card went")
    }

    /// Replaces the retired UI test AgentUITests.testApprovalInVoiceModeRequiresTap: in voice mode the approval waits
    /// for a tap; the chip opens the drawer at the card, and Run runs it.
    func testApprovalInVoiceModeRequiresTap() async throws {
        let journey = try await makeAgentJourney(script: "voice-approval", controlReplies: Self.runCommandReply)
        await journey.openSession()
        await journey.launch(.voice)
        let request = try await pending(journey, "t1")
        // The voice screen's chip for t1, as AgentVoiceView draws it: tapping it opens its card.
        let approvals = journey.model.approvalCoordinator.dockApprovals
        let chip = AgentCaptions.make(journey.model.agent.transcript, actions: journey.model.router.activity.actions)
            .ticker.first { $0.record.id == "t1" }
            .map { AgentVoiceView.chip(for: $0.record, target: $0.target, approvals: approvals) }
        let shown = String(describing: chip)
        XCTAssertEqual(chip?.isReviewable, true, "the voice chip for t1 doesn't open its card: \(shown)")
        XCTAssertEqual(chip?.accessibilityLabel.hasPrefix("run_command, needs approval"), true, shown)
        XCTAssertTrue(journey.model.agent.transcript.contains { item in
            if case .agent(_, let text, _) = item { return text.contains("I need your OK") } else { return false }
        })
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("runCommand") }, "ran before approval")

        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .expanded, reviewing: "t1")
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertNotNil(journey.card("t1"), "no card for Run")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("runCommand") }, "ran before the tap")

        await journey.model.approvalCoordinator.approve(AgentApprovalCoordinator.Expected(request))
        let ran = await journey.waitUntil { journey.controlCalls.contains { $0.hasPrefix("runCommand(make serve ENV=staging") } }
        XCTAssertTrue(ran, "calls: \(journey.controlCalls)")
    }

    /// Replaces the retired UI test AgentE2ETests.testJ3ApproveRunsCommand: the pane is outlined before Run, and Run
    /// runs the command once.
    func testJ3ApproveRunsCommand() async throws {
        let journey = try await makeAgentJourney(script: "run-command-needs-approval", controlReplies: Self.runCommandReply)
        await journey.openSession()
        await journey.launch()
        let request = try await pending(journey, "t1")
        let outlined = await journey.waitUntil { journey.isHighlighting }
        XCTAssertTrue(outlined, "the pane isn't outlined before the tap")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("runCommand") }, "ran before approval")

        await journey.model.approvalCoordinator.approve(AgentApprovalCoordinator.Expected(request))
        let ran = await journey.waitUntil { journey.toolStatus("t1")?.contains("done") == true }
        XCTAssertTrue(ran, "status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertEqual(journey.controlCalls.filter { $0.hasPrefix("runCommand") }.count, 1, "\(journey.controlCalls)")
    }

    /// Replaces the retired UI test AgentE2ETests.testJ4DenyAndTypeFreely: after a denied close_window, type freely
    /// lets typing run without a card, and the denied call never runs. (Typing into the composer itself is view code,
    /// not tested here.)
    func testJ4DenyAndTypeFreely() async throws {
        let journey = try await makeAgentJourney(script: "close-window-approval", controlReplies: ["typeText": [String: Any]()])
        await journey.openSession()
        await journey.launch()
        let request = try await pending(journey, "t1")
        await journey.model.approvalCoordinator.deny(AgentApprovalCoordinator.Expected(request))
        XCTAssertTrue(journey.toolStatus("t1")?.contains("denied") == true, "status: \(String(describing: journey.toolStatus("t1")))")
        let denied = try XCTUnwrap(journey.model.agent.toolRecord("t1"))
        XCTAssertNil(journey.model.approvalCards.state(for: denied), "the drawer would still draw the card")

        journey.model.router.policy.typeFreely = true
        await journey.model.agent.send("type make test")

        let typed = await journey.waitUntil { journey.toolStatus("t2")?.contains("done") == true }
        XCTAssertTrue(typed, "status: \(String(describing: journey.toolStatus("t2")))")
        XCTAssertTrue(journey.controlCalls.contains { $0.hasPrefix("typeText(make test") }, "calls: \(journey.controlCalls)")
        XCTAssertNil(journey.card("t2"), "a card came up for typing that types freely")
        XCTAssertFalse(journey.controlCalls.contains { $0.hasPrefix("closeWindow") }, "calls: \(journey.controlCalls)")
    }

    /// The journey records what the agent's tools ask of the app and lets UI-test settings through.
    func testJourneyRecordsControlCallsAndTakesUITestSettings() async throws {
        let journey = try await makeAgentJourney(
            script: "close-window-approval", environment: ["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY": "1"]
        )
        await journey.openSession()
        await journey.launch()
        XCTAssertTrue(journey.model.router.control is RecordingVoiceMuxAppControl)
        XCTAssertTrue(journey.model.router.policy.typeFreely)
    }
}
