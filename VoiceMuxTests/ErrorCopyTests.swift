@preconcurrency import Citadel
import NIO
@testable import VoiceMux
import XCTest

/// An unreachable server, turned-down credentials and a missing tmux read the same on the terminal's repair panel,
/// the server page, the add-server alert and the status pills: each surface's words come from `ErrorCopy`.
final class ErrorCopyTests: XCTestCase {
    private var unreachable: TerminalDisconnectReason {
        GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(ChannelError.connectTimeout(.seconds(10)))
    }

    private var turnedDown: TerminalDisconnectReason {
        GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(SSHClientError.allAuthenticationOptionsFailed)
    }

    private var tmuxMissing: TerminalDisconnectReason {
        BackendProblem.notFound.disconnectReason(for: .tmux)
    }

    private func panel(_ reason: TerminalDisconnectReason) -> GhosttyRepairPanelContent {
        GhosttyRepairPanelContent(reason: reason, sessionName: "main", serverName: "Build Box")
    }

    private func pill(_ reason: TerminalDisconnectReason) -> String {
        TerminalRuntimeStatusPresentation.projection(for: .disconnected(reason)).label
    }

    func testAnUnreachableServerReadsTheSameEverywhere() {
        let copy = ErrorCopy.unreachable
        XCTAssertEqual(copy.sentence, "Can’t reach the server. Check the address, port, network or VPN.")

        XCTAssertEqual(panel(unreachable).title, copy.title)
        XCTAssertEqual(panel(unreachable).message, "\(copy.fix) \(ErrorCopy.keepsTrying)")
        XCTAssertEqual(panel(unreachable).actions.first?.title, ErrorCopy.tryAgain)
        XCTAssertEqual(ServerCheckFailure.unreachable.message, copy.sentence)
        XCTAssertEqual(
            VoiceMuxRootModel.newServerVerificationMessage(
                for: ChannelError.connectTimeout(.seconds(10)), host: "example.com"
            ),
            copy.sentence
        )
        XCTAssertEqual(pill(unreachable), copy.status)
    }

    func testTurnedDownCredentialsReadTheSameEverywhere() {
        let copy = ErrorCopy.credentialsRejected
        XCTAssertEqual(copy.sentence, "Sign-in refused. Update the saved credentials to connect.")

        XCTAssertEqual(panel(turnedDown).title, copy.title)
        XCTAssertEqual(panel(turnedDown).message, copy.fix)
        XCTAssertEqual(panel(turnedDown).actions.map(\.title), [ErrorCopy.updateCredentials])
        XCTAssertEqual(ServerCheckFailure.authentication.message, copy.sentence)
        // While a server is added its credentials aren't saved yet: the same title, with what to check.
        let adding = VoiceMuxRootModel.newServerVerificationMessage(
            for: SSHClientError.allAuthenticationOptionsFailed, host: "example.com"
        )
        XCTAssertEqual(adding, ErrorCopy.newCredentialsRejected.sentence)
        XCTAssertTrue(adding.hasPrefix(copy.title), adding)
        XCTAssertEqual(pill(turnedDown), copy.status)
    }

    func testAMissingTmuxReadsTheSameEverywhere() {
        let copy = ErrorCopy.backend(.notFound, .tmux)
        XCTAssertEqual(copy.sentence, "tmux isn’t on the server. Install it, or set its path.")

        XCTAssertEqual(panel(tmuxMissing).title, copy.title)
        XCTAssertEqual(panel(tmuxMissing).message, copy.fix)
        XCTAssertEqual(panel(tmuxMissing).actions.map(\.title), [ErrorCopy.tryAgain, ErrorCopy.setPath])
        XCTAssertEqual(pill(tmuxMissing), copy.status)
        // The saved session's line and Edit Server's note name it the same way. (Adding a server checks SSH only,
        // so its alert never says tmux is missing.)
        XCTAssertEqual(BackendProblem.notFound.sessionRowLine(for: .tmux), "tmux missing · Set path")
        XCTAssertEqual(BackendProblem.notFound.pathNote(for: .tmux), "\(copy.title).")
    }

    /// The panel and the alerts that trust a key use the same title, words and button.
    func testAHostKeyIsReviewedInTheSameWords() {
        let changed = SSHHostKeyTrustChallenge(
            kind: .changed,
            serverID: UUID(),
            host: "build.example",
            trustedKeyType: "ssh-ed25519",
            trustedOpenSSHPublicKey: "ssh-ed25519 trusted",
            receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
        )
        let copy = ErrorCopy.HostKey(changed)
        let content = panel(GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            TrustedHostStoreError.hostKeyTrustRequired(changed)
        ))
        XCTAssertEqual(content.title, copy.title)
        XCTAssertEqual(content.message, copy.message)
        XCTAssertEqual(content.actions.map(\.title), ["Cancel", "Trust New Key"])
        XCTAssertEqual(copy.trust, "Trust New Key")
    }

    /// The words are the user's, never an error's own text, with curly apostrophes and "couldn't", never "could not".
    func testNoWordingFallsBackToTheErrorsText() {
        let message = VoiceMuxRootModel.newServerVerificationMessage(
            for: SSHTmuxControlTransportError.closed, host: "example.com"
        )
        XCTAssertEqual(message, ErrorCopy.couldNotConnect.sentence)
        for text in [
            ErrorCopy.unreachable.sentence,
            ErrorCopy.credentialsRejected.sentence,
            ErrorCopy.newCredentialsRejected.sentence,
            ErrorCopy.backend(.notFound, .tmux).sentence,
            ErrorCopy.connectionLost.sentence,
            ErrorCopy.sessionLost.sentence,
            message
        ] {
            XCTAssertFalse(text.contains("'"), text)
            XCTAssertFalse(text.contains("could not"), text)
        }
    }

    /// A tmux command that fails says what it was in words, after "Couldn’t", not tmux's name for it.
    func testAFailedTmuxCommandSaysWhatItWas() {
        XCTAssertEqual(TmuxTerminalScreenAdapter.failurePhrase(for: .splitPane), "split the pane")
        XCTAssertEqual(TmuxTerminalScreenAdapter.failurePhrase(for: .copyMode), "scroll back")
        XCTAssertEqual(TmuxTerminalScreenAdapter.failurePhrase(for: .renamePane), "rename the pane")
    }
}
