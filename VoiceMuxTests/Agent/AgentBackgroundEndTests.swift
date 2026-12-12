import XCTest
@testable import VoiceMux

/// Going to the background (a locked screen too) ends the agent's conversation, voice as well as text. A voice one
/// ends as its red X ends it, with the same end line on return; a text one also hides at once.
@MainActor
final class AgentBackgroundEndTests: XCTestCase {
    func testTheBackgroundEndsAVoiceConversationAsTheRedXDoes() async {
        let harness = makeRootModelHarness()
        await harness.model.load()
        await harness.model.agent.launch(mode: .voice)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
        let shown = harness.model.agent.presentation

        harness.model.handleAppLifecyclePhase(.background)

        let ended = await agentWaitUntil { harness.model.agent.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "phase is \(harness.model.agent.phase)")
        XCTAssertEqual(harness.agentTransports.created.first?.endCount, 1)
        XCTAssertEqual(harness.model.agent.presentation, shown, "the end line stays to be seen on return")
    }

    func testTheBackgroundWithNoConversationStartsNone() async {
        let harness = makeRootModelHarness()
        await harness.model.load()

        harness.model.handleAppLifecyclePhase(.background)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(harness.model.agent.phase, .idle)
        XCTAssertTrue(harness.agentTransports.created.isEmpty)
    }

    /// An MCP approval waiting in a voice conversation is cancelled with it, and the host server never answered.
    func testAnApprovalWaitingInAVoiceConversationIsCancelledByTheBackground() async throws {
        let harness = makeRootModelHarness(agentConfiguration: Self.hostServer, agentScript: Self.approvalScript)
        await harness.model.load()
        await harness.model.agent.launch(mode: .voice)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
        await harness.model.agent.send("host")
        XCTAssertEqual(harness.model.approvals.pending.map(\.id), ["mcp:t9"])

        harness.model.handleAppLifecyclePhase(.background)
        let ended = await agentWaitUntil { harness.model.agent.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "phase is \(harness.model.agent.phase)")
        harness.model.handleAppLifecyclePhase(.active)

        let record = try XCTUnwrap(harness.model.agent.toolRecord("mcp:t9"))
        XCTAssertEqual(harness.model.approvalCards.state(for: record), .cancelled)
        XCTAssertTrue(harness.model.approvals.pending.isEmpty)
        XCTAssertEqual(harness.agentTransports.created.first?.mcpApprovals, [:])
    }

    /// Like the red X on the voice screen, the background takes a full-screen conversation back to the dock.
    func testTheBackgroundTakesTheVoiceScreenBackToTheDock() async {
        let session = Self.makeSession()
        await session.launch(mode: .voice)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        session.presentation = .voice

        await session.endForBackground()

        XCTAssertEqual(session.phase, .ended(reason: nil))
        XCTAssertEqual(session.presentation, .docked)
    }

    /// The end line's timer runs out while the app is away, so on return the line shows for its while again.
    func testTheEndLineShowsAgainOnReturn() async {
        let gate = AgentTestGate()
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) },
            contextProvider: { [:] },
            sleep: { _ in await gate.wait() })
        await session.launch(mode: .voice)
        await session.endForBackground()
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        gate.open()
        let hidden = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hidden, "the timer ran out while the app was away")

        session.showEndLineAfterBackground()

        XCTAssertEqual(session.presentation, .docked)
        let hiddenAgain = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hiddenAgain, "then it goes, as the red X's does")
        session.showEndLineAfterBackground()
        XCTAssertEqual(session.presentation, .hidden, "only once per trip to the background")
    }

    /// A conversation the red X ended, or a new one, gets no end line on return.
    func testOnlyABackgroundEndShowsItsLineOnReturn() async {
        let session = Self.makeSession()
        await session.launch(mode: .voice)
        await session.end()
        session.presentation = .hidden
        session.showEndLineAfterBackground()
        XCTAssertEqual(session.presentation, .hidden)

        await session.endForBackground()
        await session.launch(mode: .voice)
        session.showEndLineAfterBackground()
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        XCTAssertEqual(session.presentation, .docked, "the new conversation's dock, not an end line")
    }

    /// Goes live on start; on "host" the host server holds `host_run` call t9 for approval.
    private static let approvalScript = AgentScript(steps: [
        .init(on: .start, emit: [.phase(.live)]),
        .init(on: .text, match: "host", emit: [
            .mcpApproval(id: "t9", name: "host_run", arguments: .object([
                "target": .string("work:1"), "command": .string("make deploy")
            ]))
        ])
    ])

    private static let hostServer = AgentConfiguration(
        agentID: "test-agent", tokenEndpoint: nil, voiceEnabled: true, hostServerName: "mac-mini"
    )

    private static func makeSession() -> AgentSession {
        AgentSession(transportFactory: { ScriptedAgentTransport(script: .liveOnStart) }, contextProvider: { [:] })
    }
}
