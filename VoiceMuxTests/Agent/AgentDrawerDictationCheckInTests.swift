import XCTest
@testable import VoiceMux

/// A check-in waits out dictation in the drawer's composer as it does the terminal's: in standby the drawer's mic
/// works, and a check-in's call would block it and drop what it had heard.
@MainActor
final class AgentDrawerDictationCheckInTests: XCTestCase {
    private typealias Fakes = AgentAudioCoordinatorTests

    override func tearDown() async throws {
        AgentComposerView.dictationPhaseChanged(.idle)
        try await super.tearDown()
    }

    private func makeCoordinator() -> AgentAudioCoordinator {
        let log = Fakes.CallLog()
        let (session, _) = makeSession(script: .liveOnStart)
        return AgentAudioCoordinator(
            session: session,
            dictation: Fakes.FakeDictation(isDictating: false, log: log),
            permission: Fakes.FakePermission(granted: true, log: log),
            notificationCenter: NotificationCenter(),
            activateAudioSession: {},
            sleep: { try? await Task.sleep(for: $0) }
        )
    }

    func testTheDrawersDictationCountsAsDictating() {
        let coordinator = makeCoordinator()
        XCTAssertFalse(coordinator.isDictating)
        for phase in [GhosttyComposerDictationPhase.preparing, .starting, .recording, .transcribing] {
            AgentComposerView.dictationPhaseChanged(phase)
            XCTAssertTrue(coordinator.isDictating, "\(phase)")
        }
        AgentComposerView.dictationPhaseChanged(.idle)
        XCTAssertFalse(coordinator.isDictating)
    }
}
