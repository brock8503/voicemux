import XCTest
@testable import VoiceMux

/// A dictation holds the screen on while it runs and lets it go when it stops, so the lock can't cut a long
/// dictation off.
@MainActor
final class ComposerDictationScreenAwakeTests: XCTestCase {
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for dictation")
    }

    func testDictatingHoldsTheScreenOnUntilItStops() async {
        let controller = GhosttyComposerDictationController(
            backend: GhosttyDebugComposerDictationBackend(
                configuration: GhosttyDebugComposerDictationConfiguration(transcript: "Run the focused tests")
            ),
            authorizationClient: .debugAuthorized
        )
        let reason = ScreenAwakeReason.dictation(ObjectIdentifier(controller))
        XCTAssertFalse(ScreenAwakeController.shared.reasons.contains(reason))

        controller.start(draft: "", onTranscript: { _ in }, onFailure: { _ in })
        await waitUntil { controller.phase == .recording }
        XCTAssertTrue(ScreenAwakeController.shared.reasons.contains(reason), "dictation let the screen lock")

        controller.finish()
        await waitUntil { controller.phase == .idle }
        XCTAssertFalse(
            ScreenAwakeController.shared.reasons.contains(reason), "the screen stayed held on after dictation stopped"
        )
    }
}
