import XCTest
@testable import VoiceMux

/// A check-in falling due while the user is on a phone call waits for it to end. With VoiceMux still in front (the
/// call on speaker or headphones), a call only mutes the agent's microphone, so standby came after 45 s and its
/// check-ins chimed and started a voice call over the phone call.
@MainActor
final class AgentCheckInPhoneCallTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private var transports: [ScriptedAgentTransport] = []
    private var chimes = 0
    private var onPhoneCall = false

    func testACheckInWaitsForThePhoneCallToEnd() async {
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
        scheduler.isOnPhoneCall = { [unowned self] in onPhoneCall }
        scheduler.startVoice = { [weak session] carryOn in
            guard let session else { return false }
            await session.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        onPhoneCall = true
        await clock.advance(45)
        let standingBy = await agentWaitUntil { scheduler.isStandingBy }
        XCTAssertTrue(standingBy, "\(session.phase)")

        screen = 1
        await clock.advance(120)
        await clock.advance(AgentCheckInScheduler.dictationHold)
        XCTAssertEqual(chimes, 0, "a check-in chimed during the phone call")
        XCTAssertEqual(transports.count, 1, "a check-in started a call during the phone call")

        onPhoneCall = false
        await clock.advance(AgentCheckInScheduler.dictationHold)
        let reopened = await agentWaitUntil { self.transports.count == 2 }
        XCTAssertTrue(reopened, "the check-in didn't come once the phone call ended")
        XCTAssertEqual(chimes, 1)
    }
}
