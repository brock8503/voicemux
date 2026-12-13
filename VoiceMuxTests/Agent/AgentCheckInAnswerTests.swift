import XCTest
@testable import VoiceMux

/// What a call a check-in opened leaves behind: the agent's own ask on it is kept, and the user answering even the
/// last one makes an ordinary conversation, which goes to standby again rather than end with "stopped".
@MainActor
final class AgentCheckInAnswerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var clock = CheckInTestClock()
    private var transports: [ScriptedAgentTransport] = []

    private func at(_ seconds: TimeInterval) -> Date { start + seconds }

    /// Nobody answers a check-in's call, but on it the agent asks to come back in 5 min: standby waits that 5 min,
    /// with its reason, and the ask is used up, so the next check-in's call waits its 20 s for an answer, not 3.
    func testTheAgentsAskOnAnUnansweredCheckInCallIsKept() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(45))
        XCTAssertEqual(plan.checkInDue(at: at(165), changed: true), .reopen(number: 1, reason: nil))
        plan.wentLive(at: at(166), isCheckInCall: true)
        plan.noteRequest(AgentCheckInPlan.Request(after: 300, reason: "the build"))
        XCTAssertEqual(plan.standbyDue, at(169), "3 s after the agent's last word")

        plan.enterStandby(at: at(169))
        guard case .standby(let since, let next, _, _, let reason) = plan.state else { return XCTFail("\(plan.state)") }
        XCTAssertEqual(next, at(469), "the asked-for 5 min")
        XCTAssertEqual(reason, "the build")
        XCTAssertEqual(since, at(45), "the 2 h still counts from the first quiet")
        XCTAssertNil(plan.request, "the ask is used up")

        XCTAssertEqual(plan.checkInDue(at: at(469), changed: false), .reopen(number: 2, reason: "the build"))
        plan.wentLive(at: at(470), isCheckInCall: true)
        XCTAssertEqual(plan.standbyDue, at(490), "20 s for an answer")
    }

    /// Two hours of quiet bring the last check-in; the user answers it. That's a conversation like any other: 45 s
    /// of quiet later it goes to standby, with a fresh backoff, instead of ending with "Stopped checking in".
    func testAnsweringTheLastCheckInGoesToStandbyAgain() async {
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
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }
        for wait: TimeInterval in [120, 240, 480, 960, 1800, 1800, 1800] { await clock.advance(wait) }
        let reopened = await agentWaitUntil { self.transports.count == 2 && session.phase == .live }
        XCTAssertTrue(reopened, "\(session.phase), \(transports.count) transports")
        XCTAssertEqual(scheduler.takeOpening(), AgentCheckIn.givingUpOpening)

        await session.send("still here, keep going")
        await clock.advance(45)
        let standby = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(standby, "\(session.phase)")
        XCTAssertTrue(scheduler.isStandingBy)
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 2 min")
    }
}
