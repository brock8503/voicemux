import XCTest
@testable import VoiceMux

/// The scheduler against a real session with a scripted transport and a clock the test moves: a quiet voice
/// conversation goes to standby, check-ins pass quietly or reopen it carried on, the agent's own ask sets the first.
@MainActor
final class AgentCheckInSchedulerTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private var transports: [ScriptedAgentTransport] = []
    private var chimes = 0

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
        scheduler.screenFingerprint = { [unowned self] in screen }
        scheduler.chime = { [unowned self] in chimes += 1 }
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

    func testAQuietVoiceConversationGoesToStandbyAndKeepsTheDock() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await clock.advance(44)
        XCTAssertEqual(session.phase, .live)

        await clock.advance(1)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended, "\(session.phase)")
        XCTAssertTrue(scheduler.isStandingBy)
        XCTAssertEqual(session.holdsDockAfterEnding?(), true, "the dock stays for the standby line")
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 2 min")
    }

    func testATextConversationNeverGoesToStandby() async {
        let (session, scheduler) = makeScheduler()
        await session.launch(mode: .text)
        let live = await agentWaitUntil { session.phase == .live }
        XCTAssertTrue(live)
        await clock.advance(600)
        XCTAssertEqual(session.phase, .live)
        XCTAssertFalse(scheduler.isStandingBy)
    }

    func testACheckInWithNothingNewPassesWithoutACall() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }

        await clock.advance(120)
        XCTAssertEqual(transports.count, 1, "no call for a check-in with nothing to say")
        XCTAssertEqual(chimes, 0)
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 4 min")
    }

    /// Something changed on screen: the check-in chimes and reopens the call on the dock, carrying the quiet one on
    /// under a divider, opening with its words. Nobody answers, so 20 s later it's back to standby, 4 min on.
    func testAChangeReopensTheCallCarriedOnAndAnUnansweredOneGoesBack() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await session.send("is the build done")
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }

        screen = 1
        await clock.advance(120)
        let reopened = await agentWaitUntil { session.phase == .live && self.transports.count == 2 }
        XCTAssertTrue(reopened, "\(session.phase), \(transports.count) transports")
        XCTAssertEqual(chimes, 1)
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertTrue(session.transcript.contains(.divider(id: "divider-\(session.conversation)", text: "Checked in")))
        XCTAssertEqual(scheduler.takeOpening(), AgentCheckIn.opening(reason: nil), "the check-in's words, once")
        XCTAssertNil(scheduler.takeOpening())

        await clock.advance(20)
        let back = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(back, "\(session.phase)")
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 4 min")
    }

    /// The agent asks to come back in 10 min about the build: standby 3 s after its last word, then the call
    /// reopens on time with that reason, whatever the screen did.
    func testTheAgentsAskSetsTheFirstCheckIn() async throws {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        let schedule = try XCTUnwrap(session.checkInTools[AgentCheckIn.scheduleName])
        let arguments = Data(#"{"after_seconds": 600, "reason": "the build"}"#.utf8)
        let reply = schedule(AgentToolCall(id: "c1", name: AgentCheckIn.scheduleName, arguments: arguments,
                                           expectsResponse: true))
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(json.contains(#""ok":true"#), json)

        await clock.advance(3)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Back about the build")

        await clock.advance(600)
        let reopened = await agentWaitUntil { self.transports.count == 2 && session.phase == .live }
        XCTAssertTrue(reopened)
        XCTAssertEqual(scheduler.takeOpening(), "Checking back about the build.")
    }

    func testCancellingTheAskAndBadArguments() async throws {
        let (session, scheduler) = makeScheduler()
        defer { withExtendedLifetime(scheduler) {} }
        await goLive(session)
        let schedule = try XCTUnwrap(session.checkInTools[AgentCheckIn.scheduleName])
        let cancel = try XCTUnwrap(session.checkInTools[AgentCheckIn.cancelName])
        let call = { (name: String, json: String) in
            AgentToolCall(id: "c", name: name, arguments: Data(json.utf8), expectsResponse: true)
        }
        guard case .failure = schedule(call(AgentCheckIn.scheduleName, #"{"after_seconds": 5, "reason": "x"}"#)) else {
            return XCTFail("a wait under 30 s is refused")
        }
        _ = schedule(call(AgentCheckIn.scheduleName, #"{"after_seconds": 60, "reason": "tests"}"#))
        let cancelled = cancel(call(AgentCheckIn.cancelName, "{}"))
        guard case .result(let json) = cancelled else { return XCTFail("\(cancelled)") }
        XCTAssertTrue(json.contains(#""had_one":true"#), json)
        await clock.advance(3)
        XCTAssertEqual(session.phase, .live, "no ask left: 45 s of quiet, not 3")
    }

    func testStopEndsStandbyAndTheDockGoes() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }

        scheduler.stop()

        XCTAssertFalse(scheduler.isStandingBy)
        XCTAssertEqual(session.presentation, .hidden)
        screen = 1
        await clock.advance(7200)
        XCTAssertEqual(transports.count, 1, "no check-in after Stop")
    }

    /// Two hours of quiet with nothing changing: the last check-in opens a call to say it's stopping, which ends for
    /// good 20 s later with its line.
    func testTheLastCheckInSaysItsStoppingAndEnds() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }
        for wait: TimeInterval in [120, 240, 480, 960, 1800, 1800] { await clock.advance(wait) }
        XCTAssertEqual(transports.count, 1)

        await clock.advance(1800)
        let reopened = await agentWaitUntil { self.transports.count == 2 && session.phase == .live }
        XCTAssertTrue(reopened)
        XCTAssertEqual(scheduler.takeOpening(), AgentCheckIn.givingUpOpening)
        await clock.advance(20)
        let ended = await agentWaitUntil { session.phase == .ended(reason: AgentCheckIn.stoppedLine) }
        XCTAssertTrue(ended, "\(session.phase)")
        XCTAssertFalse(scheduler.isStandingBy)
    }

    /// The orb in standby is Talk now: the user's own conversation, after which the backoff starts over.
    func testTalkingDuringStandbyMakesAnOrdinaryConversation() async {
        let (session, scheduler) = makeScheduler()
        await goLive(session)
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }

        await session.launch(mode: .voice, carryingOn: AgentCheckIn.carryOn)
        _ = await agentWaitUntil { session.phase == .live }
        XCTAssertFalse(scheduler.isStandingBy)
        await clock.advance(44)
        XCTAssertEqual(session.phase, .live, "45 s of quiet again, not the check-in's 20")
    }
}

/// A clock the test moves: sleepers wake when it passes their time.
@MainActor
final class CheckInTestClock {
    private(set) var now = Date(timeIntervalSince1970: 1_000_000)
    private var sleepers: [(until: Date, wake: CheckedContinuation<Void, Never>)] = []

    func sleep(_ seconds: TimeInterval) async {
        let until = now + seconds
        await withCheckedContinuation { sleepers.append((until, $0)) }
    }

    /// Moves on by `seconds`, waking each sleeper due on the way, in order, and letting what it starts run.
    func advance(_ seconds: TimeInterval) async {
        // A sleeper whose task was only just made registers first.
        for _ in 0..<50 { await Task.yield() }
        let end = now + seconds
        while let next = sleepers.filter({ $0.until <= end }).min(by: { $0.until < $1.until }) {
            now = max(now, next.until)
            let due = sleepers.filter { $0.until <= now }
            sleepers.removeAll { $0.until <= now }
            due.forEach { $0.wake.resume() }
            for _ in 0..<50 { await Task.yield() }
        }
        now = end
        for _ in 0..<50 { await Task.yield() }
    }
}
