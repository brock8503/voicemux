import XCTest
@testable import VoiceMux

/// The user taps Talk while a check-in's call is still starting (waiting on the microphone prompt): the call is
/// theirs. It opens without the check-in's words and stays an ordinary conversation, 45 s of quiet before standby
/// rather than a check-in call's 20 s.
@MainActor
final class AgentCheckInTalkTapTests: XCTestCase {
    private var clock = CheckInTestClock()
    private var screen = 0
    private let microphonePrompt = AgentTestGate()
    private var checkInStartsEnded = 0
    private var checkInLaunches = 0

    func testTalkTappedWhileACheckInsCallStartsMakesItTheUsers() async {
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) }, contextProvider: { [:] }
        )
        let scheduler = AgentCheckInScheduler(
            session: session, now: { [clock] in clock.now }, sleep: { [clock] in await clock.sleep($0) }
        )
        scheduler.screenFingerprint = { [unowned self] in screen }
        scheduler.chime = {}
        // As the audio coordinator does: a start cancelled while the prompt is up launches nothing.
        scheduler.startVoice = { [weak session, unowned self, microphonePrompt] carryOn in
            await microphonePrompt.wait()
            defer { checkInStartsEnded += 1 }
            guard !Task.isCancelled else { return false }
            checkInLaunches += 1
            await session?.launch(mode: .voice, presentation: .docked, carryingOn: carryOn)
            return true
        }
        await session.launch(mode: .voice)
        _ = await agentWaitUntil { session.phase == .live }
        await clock.advance(45)
        _ = await agentWaitUntil { session.phase == .ended(reason: nil) }

        screen = 1
        await clock.advance(120)
        let prompting = await microphonePrompt.reached()
        XCTAssertTrue(prompting, "the check-in's call didn't start")

        // Talk: the coordinator asks for the standby conversation to carry on, then launches the user's call.
        XCTAssertEqual(scheduler.userStartsVoice(), AgentCheckIn.carryOn)
        await session.launch(mode: .voice, presentation: .voice, carryingOn: AgentCheckIn.carryOn)
        _ = await agentWaitUntil { session.phase == .live }
        microphonePrompt.open()
        let ended = await agentWaitUntil { self.checkInStartsEnded == 1 }
        XCTAssertTrue(ended, "the check-in's start never came back from the prompt")

        XCTAssertEqual(checkInLaunches, 0, "the check-in launched over the user's call")
        XCTAssertEqual(session.presentation, .voice, "the check-in's launch docked the voice screen the user asked for")

        XCTAssertNil(scheduler.takeOpening(), "the user's call opened with the check-in's words")
        await clock.advance(20)
        XCTAssertEqual(session.phase, .live, "the user's call was taken for the check-in's, which waits 20 s")
        await clock.advance(25)
        let standby = await agentWaitUntil { session.phase == .ended(reason: nil) }
        XCTAssertTrue(standby, "45 s of quiet didn't go to standby: \(session.phase)")
    }

    func testTalkOutsideStandbyCarriesNothingOn() {
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) }, contextProvider: { [:] }
        )
        let scheduler = AgentCheckInScheduler(session: session)
        XCTAssertNil(scheduler.userStartsVoice())
    }
}
