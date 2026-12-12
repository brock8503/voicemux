import XCTest
@testable import VoiceMux

/// `startVoice` tells a check-in whether its call launched: a refused microphone opens nothing in its place.
@MainActor
final class AgentAudioCheckInStartTests: XCTestCase {
    private typealias Fakes = AgentAudioCoordinatorTests

    private var dictation: Fakes.FakeDictation!

    private func makeCoordinator(granted: Bool) -> (AgentAudioCoordinator, AgentSession) {
        let log = Fakes.CallLog()
        dictation = Fakes.FakeDictation(isDictating: false, log: log)
        let (session, _) = makeSession(script: .liveOnStart)
        let coordinator = AgentAudioCoordinator(
            session: session,
            dictation: dictation,
            permission: Fakes.FakePermission(granted: granted, log: log),
            notificationCenter: NotificationCenter(),
            activateAudioSession: {},
            sleep: { try? await Task.sleep(for: $0) }
        )
        return (coordinator, session)
    }

    func testACheckInTheMicrophoneRefusesReportsItDidNotLaunch() async {
        let (coordinator, session) = makeCoordinator(granted: false)
        let started = await coordinator.startVoice(presentation: .docked, carryingOn: AgentCheckIn.carryOn)
        XCTAssertFalse(started)
        XCTAssertEqual(session.phase, .idle, "no text conversation opens in a check-in's place")
        XCTAssertEqual(coordinator.banner, AgentAudioCoordinator.microphoneDeniedBanner)
        XCTAssertFalse(dictation.isDictationBlocked, "dictation works again")
    }

    func testACheckInWithTheMicrophoneLaunches() async {
        let (coordinator, _) = makeCoordinator(granted: true)
        let started = await coordinator.startVoice(presentation: .docked, carryingOn: AgentCheckIn.carryOn)
        XCTAssertTrue(started)
    }

    func testAStartCancelledWhileItWaitsLaunchesNothing() async {
        let (coordinator, session) = makeCoordinator(granted: true)
        let start = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.startVoice(presentation: .docked, carryingOn: AgentCheckIn.carryOn)
        }
        let started = await start.value
        XCTAssertFalse(started)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(dictation.isDictationBlocked, "dictation works again")
    }
}
