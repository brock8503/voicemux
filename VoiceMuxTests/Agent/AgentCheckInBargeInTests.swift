import XCTest
@testable import VoiceMux

/// Standby waits for the agent to finish speaking, but the user speaking ends the agent's speech: a call whose last
/// activity said "speaking" before the user talked over it still stands by at 45 s. Before, it never did, as
/// The retired AgentStandbyUITests' voice-captions script (no "listening" after the user's last word) showed.
@MainActor
final class AgentCheckInBargeInTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var transports: [ScriptedAgentTransport] = []

    private func makeScheduler() -> (AgentSession, AgentCheckInScheduler) {
        let session = AgentSession(
            transportFactory: { [unowned self] in
                let transport = ScriptedAgentTransport(script: .liveOnStart)
                transports.append(transport)
                return transport
            },
            contextProvider: { [:] }
        )
        let scheduler = AgentCheckInScheduler(
            session: session, now: { [clock] in clock.now }, sleep: { [clock] in await clock.sleep($0) }
        )
        scheduler.screenFingerprint = { 0 }
        scheduler.chime = {}
        return (session, scheduler)
    }

    func testTheUserTalkingOverTheAgentLetsTheCallStandByAt45() async {
        let (session, scheduler) = makeScheduler()
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        let transport = transports[0]

        // As voice-captions: the user asks, the agent answers, and the user talks again with no "listening" between.
        await transport.play([
            .user(text: "restart the server and check it"), .activity(.speaking),
            .agent(text: "The server's back up.", final: true), .user(text: "is it healthy now?")
        ])
        await clock.advance(44)
        XCTAssertEqual(session.phase, .live, "standby before 45 s of quiet")
        await clock.advance(1)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "no standby after the user talked over the agent: \(session.phase)")
        XCTAssertTrue(scheduler.isStandingBy)
    }

    func testTheAgentStillSpeakingWithoutTheUserHoldsStandby() async {
        let (session, scheduler) = makeScheduler()
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }

        await transports[0].play([.user(text: "read me the log"), .activity(.speaking)])
        await clock.advance(60)
        XCTAssertEqual(session.phase, .live, "standby cut the agent off while it spoke")
        XCTAssertFalse(scheduler.isStandingBy)
    }
}
