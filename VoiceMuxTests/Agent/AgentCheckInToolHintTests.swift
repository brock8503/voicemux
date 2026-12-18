import XCTest
@testable import VoiceMux

/// A live voice call is told whether it can check back, from what the agent upkeep found: to use
/// `schedule_check_in` when the call has it, why it can't when no key is saved or the tool comes next call, and
/// nothing when that is unknown, with check-ins off, or in a text conversation.
@MainActor
final class AgentCheckInToolHintTests: XCTestCase {
    private var transports: [ScriptedAgentTransport] = []
    private var hint: AgentCheckInToolHint?

    private func makeSession(
        tool: ElevenLabsAgentUpkeep.CheckInTool, enabled: Bool = true
    ) -> AgentSession {
        let session = AgentSession(
            transportFactory: { [unowned self] in
                let transport = ScriptedAgentTransport(script: .liveOnStart)
                transports.append(transport)
                return transport
            },
            contextProvider: { [:] }
        )
        hint = AgentCheckInToolHint(session: session, isEnabled: { enabled }, checkInTool: { tool })
        return session
    }

    /// The updates after the opening style line, once the hint has run.
    private func hints(after mode: AgentMode, _ session: AgentSession) async -> [String] {
        await session.launch(mode: mode)
        let live = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(live, "\(session.phase)")
        await hint?.pending?.value
        return transports.last?.contextUpdates.filter { $0 != AgentStyleInstruction.text } ?? []
    }

    func testACallWithTheToolIsToldToUseIt() async {
        let updates = await hints(after: .voice, makeSession(tool: .onCall))
        XCTAssertEqual(updates, [AgentCheckInToolHint.onCall])
        XCTAssertTrue(AgentCheckInToolHint.onCall.contains(AgentCheckIn.scheduleName))
    }

    func testNoKeyTellsTheAgentWhyItCantAndWhereTheKeyGoes() async {
        let updates = await hints(after: .voice, makeSession(tool: .noKey))
        XCTAssertEqual(updates, [AgentCheckInToolHint.noKey])
        XCTAssertTrue(AgentCheckInToolHint.noKey.contains("Settings, under ElevenLabs"))
        XCTAssertFalse(AgentCheckInToolHint.noKey.contains(AgentCheckIn.scheduleName), "never names a tool it lacks")
    }

    func testAToolAttachedThisCallSaysItWorksFromTheNext() async {
        let updates = await hints(after: .voice, makeSession(tool: .nextCall))
        XCTAssertEqual(updates, [AgentCheckInToolHint.nextCall])
    }

    func testUnknownSaysNothing() async {
        let updates = await hints(after: .voice, makeSession(tool: .unknown))
        XCTAssertEqual(updates, [])
    }

    func testCheckInsOffOrATextConversationSaysNothing() async {
        let off = await hints(after: .voice, makeSession(tool: .onCall, enabled: false))
        XCTAssertEqual(off, [])
        let text = await hints(after: .text, makeSession(tool: .onCall))
        XCTAssertEqual(text, [])
    }

    func testTheHintComesAfterTheStyleLine() async {
        let session = makeSession(tool: .onCall)
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await hint?.pending?.value
        XCTAssertEqual(transports.last?.contextUpdates, [AgentStyleInstruction.text, AgentCheckInToolHint.onCall])
    }
}
