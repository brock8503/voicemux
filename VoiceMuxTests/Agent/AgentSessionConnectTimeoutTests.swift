import XCTest
@testable import VoiceMux

@MainActor final class AgentSessionConnectTimeoutTests: XCTestCase {
    private func hangingSession(timeout: AgentTestGate) -> (AgentSession, ScriptedAgentTransport, AgentTestGate) {
        let transport = ScriptedAgentTransport(script: .liveOnStart)
        let startGate = AgentTestGate()
        transport.beforeStart = { await startGate.wait() }
        let session = AgentSession(
            transportFactory: { transport },
            contextProvider: { [:] },
            connectTimeoutSleep: { _ in await timeout.wait() }
        )
        return (session, transport, startGate)
    }

    func testVoiceThatNeverConnectsFailsWithAMicrophoneHint() async {
        let timeout = AgentTestGate()
        let (session, transport, startGate) = hangingSession(timeout: timeout)
        let launch = Task { await session.launch(mode: .voice) }
        let started = await startGate.reached()
        XCTAssertTrue(started)
        XCTAssertEqual(session.phase, .connecting)

        let waiting = await timeout.reached()
        XCTAssertTrue(waiting)
        timeout.open()
        for _ in 0..<50 where session.phase == .connecting { await Task.yield() }

        XCTAssertEqual(session.phase, .failed(message: AgentSession.voiceConnectTimeoutMessage))
        XCTAssertNil(session.mode)
        startGate.open()
        await launch.value
        XCTAssertEqual(session.phase, .failed(message: AgentSession.voiceConnectTimeoutMessage),
                       "a start that finishes after the timeout must not bring the conversation back")
        XCTAssertGreaterThanOrEqual(transport.endCount, 1, "the stalled transport is torn down")
    }

    func testTextTimeoutUsesTheTextMessage() async {
        let timeout = AgentTestGate()
        let (session, _, startGate) = hangingSession(timeout: timeout)
        let launch = Task { await session.launch(mode: .text) }
        _ = await startGate.reached()
        _ = await timeout.reached()
        timeout.open()
        for _ in 0..<50 where session.phase == .connecting { await Task.yield() }
        XCTAssertEqual(session.phase, .failed(message: AgentSession.textConnectTimeoutMessage))
        startGate.open()
        await launch.value
    }

    func testTimeoutAfterGoingLiveDoesNothing() async {
        let timeout = AgentTestGate()
        let transport = ScriptedAgentTransport(script: .liveOnStart)
        let session = AgentSession(
            transportFactory: { transport },
            contextProvider: { [:] },
            connectTimeoutSleep: { _ in await timeout.wait() }
        )
        await session.launch(mode: .voice)
        let wentLive = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(wentLive, "\(session.phase)")
        _ = await timeout.reached()
        timeout.open()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(session.phase, .live)
    }
}
