import XCTest
@testable import VoiceMux

/// A check-in held back while the user dictates (or is on a phone call) keeps standby's pace: it passes quietly
/// after its own wait, and at the 2 h give-up standby ends without a call. Before, a hold with no end held the
/// sequence still: standby outlived the 2 h, and a long-stale check-in fired the moment the hold ended.
@MainActor
final class AgentCheckInHeldTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private var transports: [ScriptedAgentTransport] = []
    private var chimes = 0
    private var dictating = false

    private func standingBy() async -> AgentCheckInScheduler {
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
        scheduler.screenFingerprint = { [unowned self] in screen }
        scheduler.chime = { [unowned self] in chimes += 1 }
        scheduler.isDictating = { [unowned self] in dictating }
        scheduler.startVoice = { [weak session] carryOn in
            guard let session else { return false }
            await session.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        let isStandingBy = await agentWaitUntil { scheduler.isStandingBy }
        XCTAssertTrue(isStandingBy, "\(session.phase)")
        return scheduler
    }

    func testDictationThatNeverEndsLetsStandbyEndAtTwoHours() async {
        let scheduler = await standingBy()
        dictating = true
        screen = 1
        await clock.advance(AgentCheckInPlan.giveUpAfter + 60)
        XCTAssertFalse(scheduler.isStandingBy, "standby outlived the 2 h while the user dictated")
        XCTAssertEqual(chimes, 0, "a check-in chimed during dictation")
        XCTAssertEqual(transports.count, 1, "a check-in started a call during dictation")
    }

    func testAHeldCheckInPassesQuietlyAndTheNextKeepsItsPace() async {
        let scheduler = await standingBy()
        dictating = true
        screen = 1
        // Due at 120 s, held for its own 120 s wait: passed quietly, the next due 240 s later (at 480 s).
        await clock.advance(250)
        dictating = false
        await clock.advance(AgentCheckInScheduler.dictationHold)
        XCTAssertEqual(transports.count, 1, "the stale check-in fired as soon as dictation stopped")

        await clock.advance(480 - 250)
        let reopened = await agentWaitUntil { self.transports.count == 2 }
        XCTAssertTrue(reopened, "the next check-in didn't come at its time")
        XCTAssertEqual(chimes, 1)
        withExtendedLifetime(scheduler) {}
    }

    /// Held the whole time, standby gives up at the 2 h whatever the agent asked for: the last check-in's time is
    /// clamped to the 2 h, but its wait isn't, so waiting out the wait overran it (to 130 min after 300 s).
    func testAHeldStandbyGivesUpAtTwoHoursWhateverTheAgentAskedFor() {
        for after: TimeInterval in [120, 300, 1500] {
            var plan = AgentCheckInPlan()
            let start = Date(timeIntervalSince1970: 0)
            plan.noteRequest(.init(after: after, reason: "the build"))
            plan.enterStandby(at: start)
            var moment = start
            var outcome: AgentCheckInPlan.CheckIn?
            while moment <= start + AgentCheckInPlan.giveUpAfter + AgentCheckInScheduler.dictationHold {
                outcome = plan.passHeld(at: moment)
                if case .giveUp = outcome { break }
                moment += AgentCheckInScheduler.dictationHold
            }
            guard case .giveUp = outcome else { return XCTFail("after \(after) s: held standby outlived the 2 h") }
            XCTAssertEqual(plan.state, .off)
        }
    }

    func testThePlanPassesAHeldCheckInAfterItsOwnWait() {
        var plan = AgentCheckInPlan()
        let start = Date(timeIntervalSince1970: 0)
        plan.noteRequest(.init(after: 300, reason: "the build"))
        plan.enterStandby(at: start)
        XCTAssertNil(plan.passHeld(at: start + 300 + 299), "passed before it was held for its own wait")
        XCTAssertEqual(plan.passHeld(at: start + 600), .passQuietly(number: 1))
        guard case .standby(_, let next, let wait, _, let reason) = plan.state else {
            return XCTFail("\(plan.state)")
        }
        XCTAssertEqual(wait, 600)
        XCTAssertEqual(next, start + 1200)
        XCTAssertEqual(reason, "the build", "the agent's reason was lost with the held check-in")
    }
}
