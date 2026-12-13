import XCTest
@testable import VoiceMux

/// The conversation's connection dropping (or the agent hanging up) while a host-server call runs: only the server
/// ever finishes an MCP call's record, so with no conversation left to hear from, the record must not stay running.
@MainActor
final class AgentConnectionDropToolTests: XCTestCase {
    private static let script = AgentScript(steps: [
        .init(on: .start, emit: [.phase(.live)]),
        .init(on: .text, match: "go", emit: [
            .mcpApproval(id: "t9", name: "host_run", arguments: .object(["command": .string("make")]))
        ]),
        .init(on: .text, match: "drop", emit: [.phase(.failed(message: "The connection dropped."))])
    ])

    func testAHostCallRunningWhenTheConnectionDropsDoesNotStayRunning() async {
        let (session, _) = makeSession(script: Self.script)
        session.mcpApprovalHandler = { _ in }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("mcp:t9")?.status == .awaitingApproval }
        await session.answerMCPApproval(callID: "t9", approved: true)
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .running)

        await session.send("drop")
        let failed = await agentWaitUntil { session.phase == .failed(message: "The connection dropped.") }
        XCTAssertTrue(failed, "\(session.phase)")

        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .failed("The conversation has ended."))
    }

    /// A text conversation switched to voice never ends: the voice one carries its transcript on, and the host
    /// call's record with it, under a new id the new conversation's server never finishes.
    func testAHostCallRunningWhenTextSwitchesToVoiceDoesNotStayRunning() async {
        let transports = [ScriptedAgentTransport(script: Self.script), ScriptedAgentTransport(script: .liveOnStart)]
        var made = 0
        let session = AgentSession(
            transportFactory: { defer { made += 1 }; return transports[made] }, contextProvider: { [:] })
        session.mcpApprovalHandler = { _ in }
        await session.launch(mode: .text)
        _ = await agentWaitUntil { session.phase == .live }
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("mcp:t9")?.status == .awaitingApproval }
        await session.answerMCPApproval(callID: "t9", approved: true)
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .running)

        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }

        let statuses = session.transcript.compactMap { item -> AgentToolStatus? in
            if case .tool(let record) = item { return record.status }
            return nil
        }
        XCTAssertEqual(statuses, [.failed("The conversation has ended.")])
    }
}
