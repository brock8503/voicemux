import XCTest
@testable import VoiceMux

/// A check-in falling due while the user's own call is connecting waits: the user's call wins, stays an ordinary
/// conversation (45 s of quiet before standby, not a check-in call's 20 s), and opens without the check-in's words.
@MainActor
final class AgentCheckInUserCallTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var transports: [ScriptedAgentTransport] = []
    private var chimes = 0
    private var screen = 0
    private let gate = AgentTestGate()

    func testACheckInDueWhileTheUsersCallConnectsWaitsForIt() async {
        let session = AgentSession(
            transportFactory: { [unowned self] in
                let transport = ScriptedAgentTransport(script: .liveOnStart)
                // The user's own call (the second) holds at connecting until the test lets it through.
                if transports.count == 1 { transport.beforeStart = { [gate] in await gate.wait() } }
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
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(scheduler.isStandingBy)

        screen = 1
        let usersCall = Task { await session.launch(mode: .voice) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        await clock.advance(120)

        XCTAssertEqual(chimes, 0, "the check-in went off over the user's call")
        XCTAssertNil(scheduler.takeOpening(), "the check-in's words were waiting for the user's call")
        gate.open()
        await usersCall.value
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(20)
        XCTAssertEqual(session.phase, .live, "the user's call was taken for the check-in's, which waits 20 s")
        XCTAssertEqual(transports.count, 2)
    }
}
