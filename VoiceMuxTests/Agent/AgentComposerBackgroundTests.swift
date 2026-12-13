@testable import VoiceMux
import SwiftUI
import XCTest

/// The drawer's composer has its own dictation, apart from the terminal's: going to the background stops it, as
/// the audio background mode would otherwise keep the microphone recording, with nothing on screen.
@MainActor
final class AgentComposerBackgroundTests: XCTestCase {
    func testGoingToTheBackgroundStopsDictationAndKeepsTheWords() async {
        let (composer, backend) = await dictatingComposer()

        AgentComposerView.scenePhaseChanged(to: .background, composer)
        await waitUntil { composer.dictationController.phase == .transcribing }
        backend.emit(.hypothesis("open the logs"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { composer.dictationController.phase == .idle }

        XCTAssertEqual(composer.draft, "open the logs")
    }

    /// A pull-down of Control Center or a call banner makes the app inactive, not backgrounded: dictation goes on.
    func testGoingInactiveKeepsDictating() async {
        let (composer, _) = await dictatingComposer()

        AgentComposerView.scenePhaseChanged(to: .inactive, composer)
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(composer.dictationController.phase, .recording)
    }

    private func dictatingComposer() async -> (GhosttyComposerModel, DictationBackendSpy) {
        let backend = DictationBackendSpy()
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: backend,
                authorizationClient: .authorizedForTests
            )
        )
        composer.startDictation()
        backend.emit(.started, for: 1)
        await waitUntil { composer.dictationController.phase == .recording }
        backend.emit(.hypothesis("open the"), for: 1)
        await waitUntil { composer.draft == "open the" }
        return (composer, backend)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the composer")
    }
}
