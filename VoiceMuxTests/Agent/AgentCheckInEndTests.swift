import XCTest
@testable import VoiceMux

/// How check-ins end on the dock: a give-up with no call to say so (held back, or its call couldn't start) takes
/// the standby dock away, and the user ending a check-in's call before it's live, from anywhere, stops checking in.
@MainActor
final class AgentCheckInEndTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private var transports: [ScriptedAgentTransport] = []
    private var dictating = false
    /// What the start reports when it doesn't launch, as the microphone refusing a check-in.
    private var refuses = false
    /// The next call's script; one with no steps stays connecting.
    private var nextScript = AgentScript.liveOnStart

    /// Live, quiet for 45 s, and standing by on the dock.
    private func standBy() async -> (AgentSession, AgentCheckInScheduler) {
        let session = AgentSession(
            transportFactory: { [unowned self] in
                let transport = ScriptedAgentTransport(script: nextScript)
                transports.append(transport)
                return transport
            },
            contextProvider: { [:] },
            // The end line's while passes at once.
            sleep: { _ in await Task.yield() }
        )
        let scheduler = AgentCheckInScheduler(
            session: session, now: { [clock] in clock.now }, sleep: { [clock] in await clock.sleep($0) }
        )
        scheduler.screenFingerprint = { [unowned self] in screen }
        scheduler.chime = {}
        scheduler.isDictating = { [unowned self] in dictating }
        scheduler.startVoice = { [unowned self, weak session] carryOn in
            guard !refuses, let session else { return false }
            await session.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        await session.launch(mode: .voice, presentation: .docked)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended && scheduler.isStandingBy, "\(session.phase)")
        XCTAssertEqual(session.presentation, .docked)
        return (session, scheduler)
    }

    /// Dictating the whole 2 h: standby gives up without a call, and the dock goes with it.
    func testAHeldGiveUpTakesTheDockAway() async {
        let (session, scheduler) = await standBy()
        dictating = true
        screen = 1
        await clock.advance(AgentCheckInPlan.giveUpAfter + 60)
        XCTAssertFalse(scheduler.isStandingBy)
        let hidden = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hidden, "the dock stayed up after standby gave up: \(session.presentation)")
    }

    /// The give-up check-in's call can't start (the microphone refused): checking in ends, and the dock goes.
    func testAGiveUpWhoseCallCantStartTakesTheDockAway() async {
        let (session, scheduler) = await standBy()
        refuses = true
        for wait: TimeInterval in [120, 240, 480, 960, 1800, 1800, 1800] { await clock.advance(wait) }
        let stopped = await agentWaitUntil { !scheduler.isStandingBy && !scheduler.isOpeningCheckIn }
        XCTAssertTrue(stopped)
        XCTAssertEqual(transports.count, 1)
        let hidden = await agentWaitUntil { session.presentation == .hidden }
        XCTAssertTrue(hidden, "the dock stayed up after the last check-in: \(session.presentation)")
    }

    /// The voice screen's End, or VoiceOver's End conversation, while a check-in's call connects: as the dock's X,
    /// it stops checking in, rather than count as a call nobody answered and go back to standby.
    func testEndingACheckInsCallBeforeItsLiveAnywhereStopsCheckingIn() async {
        let (session, scheduler) = await standBy()
        nextScript = AgentScript(steps: [])
        screen = 1
        await clock.advance(120)
        let connecting = await agentWaitUntil { scheduler.isOpeningCheckIn && session.phase == .connecting }
        XCTAssertTrue(connecting, "\(session.phase)")

        await session.end()

        XCTAssertFalse(scheduler.isStandingBy, "ending the call went back to standby")
        screen = 2
        await clock.advance(7200)
        XCTAssertEqual(transports.count, 2, "a check-in came after the user ended one")
    }

    /// A check-in's call that fails to connect (the network down) is one nobody answered: back to standby.
    func testACheckInsCallThatFailsGoesBackToStandby() async {
        let (session, scheduler) = await standBy()
        nextScript = AgentScript(steps: [])
        screen = 1
        await clock.advance(120)
        _ = await agentWaitUntil { scheduler.isOpeningCheckIn && session.phase == .connecting }
        await session.end(reason: "The connection dropped.")
        let back = await agentWaitUntil { scheduler.isStandingBy }
        XCTAssertTrue(back, "\(session.phase)")
        XCTAssertEqual(scheduler.standbyLine(at: clock.now), "Standing by. Next check-in in 4 min")
    }
}
