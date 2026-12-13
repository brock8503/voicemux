import XCTest
@testable import VoiceMux

/// The agent's hang-up goes to standby only when it's the server's silence timeout, after 10 s or more of quiet.
/// The agent ending the call itself, soon after its last word, stops check-ins as the user's X does; a check-in's
/// call, or one the agent asked to come back from, goes back to standby either way.
@MainActor
final class AgentHangUpStandbyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var clock = CheckInTestClock()

    private func at(_ seconds: TimeInterval) -> Date { start + seconds }

    func testAHangUpAfterTenSecondsOfQuietGoesToStandby() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.noteActivity(at: at(5), byUser: false)

        XCTAssertTrue(plan.agentHangUpGoesToStandby(at: at(5 + AgentCheckInPlan.silenceHangUpQuiet)))
        XCTAssertTrue(plan.agentHangUpGoesToStandby(at: at(50)), "the silence timeout, after ~45 s")
    }

    func testAHangUpSoonAfterTheAgentsLastWordDoesNot() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.noteActivity(at: at(5), byUser: false)

        XCTAssertFalse(plan.agentHangUpGoesToStandby(at: at(8)), "end_call a few seconds after its goodbye")
        XCTAssertFalse(plan.agentHangUpGoesToStandby(at: at(5 + AgentCheckInPlan.silenceHangUpQuiet - 0.5)))
    }

    func testACheckInsCallOrAnAskGoesToStandbyHoweverSoon() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(45))
        _ = plan.checkInDue(at: at(165), changed: true)
        plan.wentLive(at: at(166), isCheckInCall: true)
        XCTAssertTrue(plan.agentHangUpGoesToStandby(at: at(168)), "a check-in's call the agent closed")

        var asked = AgentCheckInPlan()
        asked.wentLive(at: at(0))
        asked.noteRequest(AgentCheckInPlan.Request(after: 300, reason: "the build"))
        XCTAssertTrue(asked.agentHangUpGoesToStandby(at: at(1)), "the agent asked to come back, then hung up")
    }

    /// Through the scheduler: a quick hang-up ends with check-ins off; one after the quiet stands by.
    func testTheSchedulerStandsByOnlyForTheSilenceHangUp() async {
        let quick = await hangUp(afterQuiet: 3)
        XCTAssertFalse(quick.isStandingBy)
        let silent = await hangUp(afterQuiet: 30)
        XCTAssertTrue(silent.isStandingBy)
    }

    private func hangUp(afterQuiet seconds: TimeInterval) async -> AgentCheckInScheduler {
        clock = CheckInTestClock()
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) }, contextProvider: { [:] }
        )
        let scheduler = AgentCheckInScheduler(
            session: session, now: { [clock] in clock.now }, sleep: { [clock] in await clock.sleep($0) }
        )
        scheduler.screenFingerprint = { 0 }
        scheduler.chime = {}
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(seconds)
        await session.end(reason: AgentCheckIn.agentHungUp)
        return scheduler
    }
}
