import XCTest
@testable import VoiceMux

/// A hosted agent that asks "Are you still there?" every 30 s of silence (ElevenLabs' turn timeout) must not keep a
/// quiet call from standby: its prompts aren't the user's sound. Quiet counts from the user's last word, the agent's
/// answer to it, or a tool's end; standby waits for the agent to finish speaking, ends the call (so the hosted agent
/// stops prompting), and the first check-in comes 2 min later.
@MainActor
final class AgentCheckInRepromptTests: XCTestCase {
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
        scheduler.startVoice = { [weak session] carryOn in
            await session?.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        return (session, scheduler)
    }

    private func goLive(_ session: AgentSession) async {
        await session.launch(mode: .voice)
        let live = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(live, "\(session.phase)")
    }

    /// The agent's prompt: it speaks a line, then listens again.
    private func reprompt(_ transport: ScriptedAgentTransport) async {
        await transport.play([
            .activity(.speaking), .agent(text: "Are you still there?", final: true), .activity(.listening)
        ])
    }

    func testAnAgentThatRepromptsEvery30SecondsStillStandsByAt45AndChecksInAt2Minutes() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        let transport = transports[0]

        await clock.advance(30)
        await reprompt(transport)
        await clock.advance(14)
        XCTAssertEqual(session.phase, .live, "standby before 45 s of quiet")

        await clock.advance(1)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "no standby at 45 s with the agent prompting: \(session.phase)")
        XCTAssertTrue(scheduler.isStandingBy)
        XCTAssertEqual(transport.endCount, 1, "standby ends the call, so the hosted agent stops prompting")
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 2 min")

        await clock.advance(120)
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 4 min",
                       "the first check-in didn't come at 2 min")
    }

    func testStandbyWaitsForTheAgentToFinishSpeaking() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        let transport = transports[0]

        await clock.advance(40)
        await transport.play([.activity(.speaking), .agent(text: "Are you still there?", final: false)])
        await clock.advance(10)
        XCTAssertEqual(session.phase, .live, "standby cut the agent off mid-sentence")
        XCTAssertFalse(scheduler.isStandingBy)

        await transport.play([.agent(text: "Are you still there? I'm here.", final: true), .activity(.listening)])
        await clock.advance(0)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "no standby once the agent stopped: \(session.phase)")
    }

    func testTheAgentsAnswerToTheUserStillCountsAsSound() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        let transport = transports[0]

        await clock.advance(20)
        await transport.play([.user(text: "What's the build doing?")])
        await clock.advance(10)
        await transport.play([
            .activity(.speaking), .agent(text: "Still compiling.", final: true), .activity(.listening)
        ])
        await clock.advance(44)
        XCTAssertEqual(session.phase, .live, "quiet counted from before the agent's answer")
        await clock.advance(1)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "\(session.phase)")
        XCTAssertTrue(scheduler.isStandingBy)
    }
}
