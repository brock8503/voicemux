import XCTest
@testable import VoiceMux

/// The agent hanging up while a host-server call runs: the conversation has ended, so the call's record can't stay
/// running. Replaces the retired UI test
/// AgentHostCallEndUITests.testAHostCallRunningAtTheHangUpShowsTheConversationEnded (AgentConnectionDropToolTests
/// covers the connection dropping instead).
@MainActor
final class AgentHostCallHangUpTests: XCTestCase {
    func testAHostCallRunningWhenTheAgentHangsUpSaysTheConversationEnded() async {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, match: "go", emit: [
                .mcpApproval(id: "t9", name: "host_run", arguments: .object(["command": .string("make")]))
            ]),
            .init(on: .text, match: "bye", emit: [
                .agent(text: "Goodbye for now.", final: true),
                .phase(.ended(reason: "The agent ended the conversation."))
            ])
        ])
        let (session, _) = makeSession(script: script)
        session.mcpApprovalHandler = { _ in }
        await launchLive(session)
        await session.send("go")
        _ = await agentWaitUntil { session.toolRecord("mcp:t9")?.status == .awaitingApproval }
        await session.answerMCPApproval(callID: "t9", approved: true)
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .running)

        await session.send("bye")
        let ended = await agentWaitUntil { session.phase == .ended(reason: "The agent ended the conversation.") }
        XCTAssertTrue(ended, "\(session.phase)")
        XCTAssertEqual(session.toolRecord("mcp:t9")?.status, .failed("The conversation has ended."))
    }
}
