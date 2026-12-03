@testable import VoiceMux
import XCTest

/// The drawer composer's Send, as dictation runs.
@MainActor
final class AgentComposerSendTests: XCTestCase {
    func testSendWhileRecordingSendsTheFinalTranscript() async {
        let (composer, backend) = await dictatingComposer()
        var sent: [String] = []

        AgentComposerView.send(from: composer, isEnabled: true) { sent.append($0) }
        backend.emit(.hypothesis("open the logs"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { !sent.isEmpty }

        XCTAssertEqual(sent, ["open the logs"])
        XCTAssertEqual(composer.draft, "")
    }

    func testSendAfterStopSendsTheFinalTranscript() async {
        let (composer, backend) = await dictatingComposer()
        var sent: [String] = []

        composer.dictationController.finish()
        AgentComposerView.send(from: composer, isEnabled: true) { sent.append($0) }
        backend.emit(.hypothesis("open the logs"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { !sent.isEmpty }

        XCTAssertEqual(sent, ["open the logs"])
        XCTAssertEqual(composer.draft, "")
    }

    func testSendWhileDictationStartsSendsWhatIsHeard() async {
        let backend = DictationBackendSpy()
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: backend,
                authorizationClient: .authorizedForTests
            )
        )
        var sent: [String] = []
        composer.startDictation()
        await waitUntil { backend.actions.contains(.start(1)) }

        AgentComposerView.send(from: composer, isEnabled: true) { sent.append($0) }
        backend.emit(.started, for: 1)
        await waitUntil { composer.dictationController.phase == .transcribing }
        backend.emit(.hypothesis("hi"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { !sent.isEmpty }

        XCTAssertEqual(sent, ["hi"])
    }

    /// The conversation stopping while the user dictates keeps what was heard in the draft.
    func testConversationStoppingWhileDictatingKeepsTheWords() async {
        let (composer, backend) = await dictatingComposer()

        AgentComposerView.conversationStopped(composer)
        await waitUntil { composer.dictationController.phase == .transcribing }
        backend.emit(.hypothesis("open the logs"), for: 1)
        backend.emit(.completed, for: 1)
        await waitUntil { composer.dictationController.phase == .idle }

        XCTAssertEqual(composer.draft, "open the logs")
    }

    /// Send is on only when there is something to send: a draft of only spaces and new lines sends nothing.
    func testSendIsOffForADraftOfOnlyWhitespace() {
        XCTAssertFalse(AgentComposerView.canSend(draft: "  \n", isEnabled: true, isDictating: false))
        XCTAssertFalse(AgentComposerView.canSend(draft: "", isEnabled: true, isDictating: false))
        XCTAssertTrue(AgentComposerView.canSend(draft: " hi ", isEnabled: true, isDictating: false))
        // Dictating, Send waits for the words, so it is on before any are in.
        XCTAssertTrue(AgentComposerView.canSend(draft: " ", isEnabled: true, isDictating: true))
        XCTAssertFalse(AgentComposerView.canSend(draft: "hi", isEnabled: false, isDictating: false))
    }

    func testSendWithNothingToSendKeepsTheDraft() {
        let composer = GhosttyComposerModel()
        composer.draft = "  \n"
        var sent: [String] = []

        AgentComposerView.send(from: composer, isEnabled: true) { sent.append($0) }

        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(composer.draft, "  \n")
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
