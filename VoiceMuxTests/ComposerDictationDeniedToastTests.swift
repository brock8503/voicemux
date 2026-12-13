import XCTest
@testable import VoiceMux

/// Dictation with the microphone or speech recognition turned off says so in a toast that opens Settings, where
/// it's turned on; other dictation failures have no action.
@MainActor
final class ComposerDictationDeniedToastTests: XCTestCase {
    private let toasts = VoiceMuxToastQueue(announce: { _ in })

    private func composer(denied result: GhosttyComposerDictationAuthorizationClient.Result) -> GhosttyComposerModel {
        GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: DictationBackendSpy(),
                authorizationClient: GhosttyComposerDictationAuthorizationClient(
                    knownResult: { _ in result },
                    requestSpeechAuthorization: { .denied },
                    requestMicrophoneAuthorization: { false }
                )
            ),
            history: nil,
            toasts: toasts
        )
    }

    private func waitForToast() async {
        for _ in 0..<200 where toasts.current == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testMicrophoneDeniedOffersOpenSettings() async {
        composer(denied: .microphoneDenied).startDictation()
        await waitForToast()
        XCTAssertEqual(toasts.current?.message, "Allow microphone access in Settings to use dictation.")
        XCTAssertEqual(toasts.current?.action?.title, "Open Settings")
    }

    func testSpeechRecognitionDeniedOffersOpenSettings() async {
        composer(denied: .speechRecognitionDenied).startDictation()
        await waitForToast()
        XCTAssertEqual(toasts.current?.message, "Allow speech recognition in Settings to use dictation.")
        XCTAssertEqual(toasts.current?.action?.title, "Open Settings")
    }

    func testOtherDictationFailuresHaveNoAction() {
        let model = GhosttyComposerModel(history: nil, toasts: toasts)
        model.dictationFailed("No speech was heard.")
        XCTAssertNil(toasts.current?.action)
    }
}
