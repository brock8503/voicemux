import XCTest
@testable import VoiceMux

/// A check-in's call that can't start, or mustn't: the microphone refused, Stop while it waits, Settings' toggle
/// turned off mid-plan, and the user dictating when one falls due.
@MainActor
final class AgentCheckInStartTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private var transports: [ScriptedAgentTransport] = []
    private var chimes = 0
    private var enabled = true
    private var dictating = false
    /// While false, the check-in's start waits, as on the microphone prompt.
    private var released = true
    /// What the start reports when it doesn't launch, as the microphone refusing a check-in.
    private var refuses = false
    /// The next call's script; one with no steps stays connecting.
    private var nextScript = AgentScript.liveOnStart

    private func makeScheduler() -> (AgentSession, AgentCheckInScheduler) {
        let session = AgentSession(
            transportFactory: { [unowned self] in
                let transport = ScriptedAgentTransport(script: nextScript)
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
        scheduler.isEnabled = { [unowned self] in enabled }
        scheduler.isDictating = { [unowned self] in dictating }
        scheduler.startVoice = { [unowned self, weak session] carryOn in
            while !released, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            guard !refuses, !Task.isCancelled, let session else { return false }
            await session.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        return (session, scheduler)
    }

    /// Live, quiet for 45 s, and standing by with the first check-in 2 min on.
    private func standBy() async -> (AgentSession, AgentCheckInScheduler) {
        let (session, scheduler) = makeScheduler()
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        let ended = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(ended && scheduler.isStandingBy, "\(session.phase)")
        return (session, scheduler)
    }

    func testACheckInTheMicrophoneRefusesGoesBackToStandby() async {
        let (_, scheduler) = await standBy()
        refuses = true
        screen = 1
        await clock.advance(120)
        let back = await agentWaitUntil { scheduler.standbyLine(at: self.clock.now)?.hasSuffix("4 min") == true }
        XCTAssertTrue(back, scheduler.standbyLine(at: clock.now) ?? "no line")
        XCTAssertEqual(chimes, 1)
        XCTAssertEqual(transports.count, 1, "no call launched")
        XCTAssertNil(scheduler.takeOpening(), "the next conversation doesn't get the check-in's words")
    }

    func testStopWhileACheckInStartsLaunchesNothing() async {
        let (session, scheduler) = await standBy()
        released = false
        screen = 1
        await clock.advance(120)
        XCTAssertEqual(chimes, 1)

        scheduler.stop()
        released = true
        try? await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(transports.count, 1, "the start was cancelled")
        XCTAssertNotEqual(session.phase, .live)
        XCTAssertFalse(scheduler.isStandingBy)
        XCTAssertNil(scheduler.takeOpening())
    }

    func testTurnedOffInSettingsStopsStandbyAtOnce() async {
        let (_, scheduler) = await standBy()
        enabled = false
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        let stopped = await agentWaitUntil { !scheduler.isStandingBy }
        XCTAssertTrue(stopped, "stopped without waiting for the next check-in")
    }

    /// X while a check-in's call connects: the button stops checking in, then ends the call.
    func testEndingACheckInBeforeItsLiveStopsCheckingIn() async {
        let (session, scheduler) = await standBy()
        nextScript = AgentScript(steps: [])
        screen = 1
        await clock.advance(120)
        let connecting = await agentWaitUntil { scheduler.isOpeningCheckIn && session.phase == .connecting }
        XCTAssertTrue(connecting, "\(session.phase)")

        scheduler.stop()
        await session.end()

        XCTAssertFalse(scheduler.isStandingBy)
        screen = 2
        await clock.advance(7200)
        XCTAssertEqual(chimes, 1, "no more check-ins")
    }

    func testTurnedOffMidConversationItStaysOpen() async {
        let (session, scheduler) = makeScheduler()
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        enabled = false
        await clock.advance(45)
        XCTAssertEqual(session.phase, .live, "no hang-up once Check In After Silence is off")
        XCTAssertFalse(scheduler.isStandingBy)
    }

    func testTurnedOffInStandbyNoCheckInComes() async {
        let (_, scheduler) = await standBy()
        enabled = false
        screen = 1
        await clock.advance(7200)
        XCTAssertEqual(chimes, 0)
        XCTAssertEqual(transports.count, 1)
        XCTAssertFalse(scheduler.isStandingBy)
    }

    func testACheckInWaitsForDictationToFinish() async {
        let (_, scheduler) = await standBy()
        dictating = true
        screen = 1
        await clock.advance(120)
        await clock.advance(AgentCheckInScheduler.dictationHold)
        XCTAssertEqual(chimes, 0, "no check-in while the user dictates")

        dictating = false
        await clock.advance(AgentCheckInScheduler.dictationHold)
        let reopened = await agentWaitUntil { self.transports.count == 2 }
        XCTAssertTrue(reopened)
        XCTAssertEqual(chimes, 1)
        _ = scheduler
    }

    /// On by default; a launch argument's "NO" (a string, not a Bool) turns it off, as the UI tests do.
    func testTheSettingReadsAStringNoAsOff() throws {
        let suite = "AgentCheckInStartTests.setting"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(AgentCheckInSettingsRow.isEnabled(defaults))
        defaults.set("NO", forKey: AgentCheckInSettingsRow.isEnabledKey)
        XCTAssertFalse(AgentCheckInSettingsRow.isEnabled(defaults))
        defaults.set(true, forKey: AgentCheckInSettingsRow.isEnabledKey)
        XCTAssertTrue(AgentCheckInSettingsRow.isEnabled(defaults))
    }
}
