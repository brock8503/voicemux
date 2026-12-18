import XCTest
@testable import VoiceMux

/// A message that fails to send fails its conversation: the transport ends with it, so nothing (a voice
/// conversation's microphone, the agent's tool calls) goes on behind the failure line. A send that fails after a
/// newer conversation started leaves that one alone.
@MainActor final class AgentSessionSendFailureTests: XCTestCase {
    func testFailedSendEndsTheTransport() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .voice)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        transport.failSend = true

        await session.send("check the build")

        if case .failed = session.phase {} else { XCTFail("the failure isn't shown: \(session.phase)") }
        XCTAssertEqual(transport.endCount, 1, "the failed conversation's transport is still open")
        XCTAssertNil(session.mode)
        XCTAssertEqual(session.composerDraft, "check the build")
    }

    func testSendFailingAfterASwitchToVoiceLeavesTheVoiceConversation() async {
        let text = ScriptedAgentTransport(script: .liveOnStart)
        let voice = ScriptedAgentTransport(script: .liveOnStart)
        var transports = [text, voice]
        let session = AgentSession(transportFactory: { transports.removeFirst() }, contextProvider: { [:] })
        await session.launch(mode: .text)
        let textLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(textLive, "\(session.phase)")
        let gate = AgentTestGate()
        text.beforeSend = { await gate.wait() }
        text.failSend = true

        let sending = Task { await session.send("check the build") }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        await session.launch(mode: .voice)
        let voiceLive = await agentWaitUntil { session.phase == .live && session.mode == .voice }
        XCTAssertTrue(voiceLive, "\(session.phase)")
        gate.open()
        await sending.value

        XCTAssertEqual(session.phase, .live, "the old conversation's failed send failed the voice one")
        XCTAssertEqual(session.mode, .voice)
        XCTAssertEqual(voice.endCount, 0)
        XCTAssertTrue(session.composerDraft.contains("check the build"), "the unsent message is lost")
    }
}
