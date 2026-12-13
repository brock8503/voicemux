import XCTest
@testable import VoiceMux

/// Send tapped while dictation starts, and then nothing is heard: a draft with text still goes, as if dictation had
/// never begun; an empty draft sends nothing and says no speech was heard, as before.
@MainActor
final class DictationNoSpeechSendTests: XCTestCase {
    private func controller() -> (GhosttyComposerDictationController, DictationBackendSpy) {
        let backend = DictationBackendSpy()
        return (GhosttyComposerDictationController(backend: backend, authorizationClient: .authorizedForTests), backend)
    }

    private func sendWhileStartingThenHearNothing(draft: String) async -> (sent: Bool, failure: String?) {
        let (controller, backend) = controller()
        var sent = false
        var failure: String?
        controller.start(draft: draft, onTranscript: { _ in }, onFailure: { failure = $0 })
        await waitUntil { backend.actions.contains(.start(1)) }
        controller.finish(afterTranscription: { sent = true })
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .transcribing }
        backend.emit(.completed, for: 1)
        await waitUntil { controller.phase == .idle }
        return (sent, failure)
    }

    func testADraftWithTextIsSentWhenNothingIsHeard() async {
        let result = await sendWhileStartingThenHearNothing(draft: "ls -la")

        XCTAssertTrue(result.sent, "the draft's text was dropped")
        XCTAssertNil(result.failure)
    }

    func testAnEmptyDraftSendsNothingAndSaysNoSpeech() async {
        let result = await sendWhileStartingThenHearNothing(draft: " \n")

        XCTAssertFalse(result.sent)
        XCTAssertEqual(result.failure, "No speech detected. Try again.")
    }

    func testTheDrawerSendsItsDraftWhenNothingIsHeard() async {
        let (controller, backend) = controller()
        let composer = GhosttyComposerModel(dictationController: controller, history: nil)
        composer.draft = "is the build done"
        var delivered: [String] = []
        composer.startDictation()
        await waitUntil { backend.actions.contains(.start(1)) }

        AgentComposerView.send(from: composer, isEnabled: true) { delivered.append($0) }
        backend.emit(.started, for: 1)
        await waitUntil { controller.phase == .transcribing }
        backend.emit(.completed, for: 1)
        await waitUntil { !delivered.isEmpty }

        XCTAssertEqual(delivered, ["is the build done"])
        XCTAssertEqual(composer.draft, "")
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for dictation")
    }
}
