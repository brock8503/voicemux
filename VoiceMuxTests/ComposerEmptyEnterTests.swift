@testable import VoiceMux
import XCTest

/// The terminal composer sends Enter alone with nothing written, as an empty line at the prompt; the agent's
/// composer has nothing to send then.
@MainActor
final class ComposerEmptyEnterTests: XCTestCase {
    private final class Pane {
        var pastes: [String] = []
        var enters = 0
        var acceptsEnter = true
    }

    private func destination(_ pane: Pane) -> GhosttyComposerSubmissionDestination {
        GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: "main",
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { pane.pastes.append($0); return true },
            sendEnter: { pane.enters += 1; return pane.acceptsEnter }
        )
    }

    private func waitUntilSent(_ composer: GhosttyComposerModel) async {
        for _ in 0..<200 where composer.isSubmitting {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(composer.isSubmitting)
    }

    func testAnEmptySendIsOneEnterWithNoPasteAndNoHistory() async {
        let recorder = ComposerHistoryRecorder()
        let composer = GhosttyComposerModel(history: recorder)
        let pane = Pane()

        composer.submit(to: destination(pane))
        XCTAssertTrue(composer.isSubmitting)
        await waitUntilSent(composer)

        XCTAssertEqual(pane.enters, 1)
        XCTAssertEqual(pane.pastes, [])
        XCTAssertEqual(recorder.all, [], "an empty line went into the history")
        XCTAssertEqual(composer.draft, "")
        XCTAssertNil(composer.statusMessage)

        composer.submit(to: destination(pane))
        await waitUntilSent(composer)
        XCTAssertEqual(pane.enters, 2, "each empty send is one Enter")
    }

    func testAnEnterThePaneRefusesSaysSo() async {
        let toasts = VoiceMuxToastQueue(announce: { _ in })
        let composer = GhosttyComposerModel(history: ComposerHistoryRecorder(), toasts: toasts)
        let pane = Pane()
        pane.acceptsEnter = false
        composer.submit(to: destination(pane))
        await waitUntilSent(composer)
        XCTAssertEqual(toasts.current?.message, "Couldn’t send Enter.")
    }

    func testADraftStillGoesWithItsOwnEnter() async {
        let composer = GhosttyComposerModel(history: ComposerHistoryRecorder())
        let pane = Pane()
        composer.draft = "ls"
        composer.submit(to: destination(pane))
        await waitUntilSent(composer)
        XCTAssertEqual(pane.pastes, ["ls"])
        XCTAssertEqual(pane.enters, 1)
    }

    /// Send is on with nothing written only in a composer that sends Enter then: the terminal's, not the agent's.
    func testSendIsOnWhenEmptyOnlyWhereItSendsEnter() {
        func canSend(_ sendsEnterWhenEmpty: Bool, hasContent: Bool = false, canSubmit: Bool = true) -> Bool {
            GhosttyComposeBarSubmissionState.resolve(
                isSubmitting: false, isSendQueued: false, canSubmit: canSubmit, hasContent: hasContent,
                areAttachmentsReady: true, dictationPhase: .idle, sendsEnterWhenEmpty: sendsEnterWhenEmpty
            ).isSendEnabled
        }
        XCTAssertTrue(canSend(true))
        XCTAssertFalse(canSend(false))
        XCTAssertFalse(canSend(true, canSubmit: false), "a composer that can't send stays off")
        XCTAssertTrue(GhosttyComposeBarOptions.terminal.sendsEnterWhenEmpty)
        XCTAssertFalse(GhosttyComposeBarOptions(identifierPrefix: "agent.composer").sendsEnterWhenEmpty)
    }

    /// Intended (user decision, 2026-12-07): the terminal's Send is drawn in the full accent with nothing written,
    /// as it is with a draft, because it is on and sends Enter. Not a bug to grey out.
    func testSendKeepsTheAccentWithAnEmptyComposer() {
        let empty = GhosttyComposeBarSubmissionState.resolve(
            isSubmitting: false, isSendQueued: false, canSubmit: true, hasContent: false,
            areAttachmentsReady: true, dictationPhase: .idle, sendsEnterWhenEmpty: true
        )
        let written = GhosttyComposeBarSubmissionState.resolve(
            isSubmitting: false, isSendQueued: false, canSubmit: true, hasContent: true,
            areAttachmentsReady: true, dictationPhase: .idle, sendsEnterWhenEmpty: true
        )
        XCTAssertEqual(empty.sendAppearance, .init(fill: .fill, opacity: 1))
        XCTAssertEqual(empty.sendAppearance, written.sendAppearance)
    }
}
