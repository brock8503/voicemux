import XCTest
@testable import VoiceMux

/// A dictation that heard nothing says so in a warning toast, and starting another takes the toast away.
@MainActor
final class ComposerDictationNoSpeechToastTests: XCTestCase {
    private let toasts = VoiceMuxToastQueue(announce: { _ in })

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the composer")
    }

    func testNoSpeechWarnsAndDictatingAgainClearsTheWarning() async {
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(transcript: nil)
            ),
            authorizationClient: .debugAuthorized
        )
        let composer = GhosttyComposerModel(dictationController: controller, history: nil, toasts: toasts)

        composer.startDictation()
        await waitUntil { controller.phase == .recording }
        // Stop's own call: the synchronous finish, not the async one that waits for the microphone.
        let stop: () -> Void = composer.finishDictation
        stop()
        await waitUntil { self.toasts.current != nil }
        XCTAssertEqual(toasts.current?.message, "No speech detected. Try again.")
        XCTAssertEqual(toasts.current?.severity, .warning)

        await waitUntil { controller.phase == .idle }
        composer.startDictation()
        await waitUntil { controller.phase == .recording }
        XCTAssertNil(toasts.current, "dictating again left the no-speech warning up")
        composer.cancelDictation()
    }
}
