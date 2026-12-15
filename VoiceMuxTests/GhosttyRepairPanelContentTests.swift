import NIO
import XCTest
@testable import VoiceMux

/// The panel over a session that couldn't open or stopped, for each way that happens, from the reason the
/// session reports.
final class GhosttyRepairPanelContentTests: XCTestCase {
    private static let server = SavedServer(displayName: "Lab", host: "lab.example.test", username: "builder")

    private func panel(_ reason: TerminalDisconnectReason?) -> GhosttyRepairPanelContent {
        GhosttyRepairPanelContent(reason: reason, sessionName: "main", serverName: Self.server.displayName)
    }

    private func titles(_ content: GhosttyRepairPanelContent) -> [String] {
        content.actions.map(\.title)
    }

    /// Offline, the server isn't the problem: the panel says the network is gone and that the session comes back
    /// with it, while Try Again stays.
    func testOfflineSaysTheNetworkIsGoneRatherThanTheServer() {
        let content = panel(TerminalDisconnectReason(kind: .serverUnreachable, message: "connect failed", isOffline: true))
        XCTAssertEqual(content.title, "You’re offline")
        XCTAssertEqual(content.message, "VoiceMux reconnects when you’re back online.")
        XCTAssertEqual(titles(content), ["Try Again"], "Edit Server doesn't bring the network back")

        let online = panel(TerminalDisconnectReason(kind: .serverUnreachable, message: "connect failed"))
        XCTAssertEqual(online.title, "Can’t reach the server")
        XCTAssertEqual(
            TerminalRuntimeStatusPresentation.projection(for: .disconnected(
                TerminalDisconnectReason(kind: .serverUnreachable, message: "x", isOffline: true)
            )).label,
            "Offline"
        )
    }

    func testAServerSeenForTheFirstTimeShowsItsKey() {
        let challenge = hostKeyChallenge(.unknown, key: Self.validKey)
        let content = panel(TerminalDisconnectReason(kind: .hostKey, message: "trust required", hostKeyChallenge: challenge))

        XCTAssertEqual(content.title, "Check this server’s key")
        XCTAssertEqual(
            content.message,
            "First connection to lab.example.test. Trust it only if this fingerprint matches the server."
        )
        XCTAssertEqual(content.hostKey, "ssh-ed25519 \(challenge.receivedKeyFingerprint!)")
        XCTAssertEqual(titles(content), ["Cancel", "Trust Server"])
        XCTAssertEqual(content.actions.last?.isPrimary, true)
    }

    /// Off port 22 the panel names the port with the host, so the key is checked against the right server.
    func testAServerOffPort22IsNamedWithItsPort() {
        var challenge = hostKeyChallenge(.unknown, key: Self.validKey)
        challenge.port = 2222
        let content = panel(TerminalDisconnectReason(kind: .hostKey, message: "trust required", hostKeyChallenge: challenge))

        XCTAssertEqual(
            content.message,
            "First connection to lab.example.test:2222. Trust it only if this fingerprint matches the server."
        )
    }

    func testTheTrustAlertNamesTheKeyTypeAndBreaksTheFingerprintIntoWholeLines() {
        let challenge = hostKeyChallenge(.unknown, key: Self.validKey)
        let fingerprint = challenge.receivedKeyFingerprint!
        let lines = challenge.receivedKeyFingerprintLines!.split(separator: "\n").map(String.init)

        XCTAssertEqual(lines.first, "ssh-ed25519", "the alert says which of the server's keys it shows")
        XCTAssertEqual(lines.dropFirst().joined(), fingerprint)
        XCTAssertEqual(lines.dropFirst().map(\.count), [25, fingerprint.count - 25])
    }

    func testAChangedKeyIsTrustedAsANewKey() {
        let content = panel(TerminalDisconnectReason(
            kind: .hostKey,
            message: "trust required",
            hostKeyChallenge: hostKeyChallenge(.changed, key: Self.validKey)
        ))

        XCTAssertEqual(content.title, "This server’s key has changed")
        XCTAssertEqual(
            content.message,
            "lab.example.test has a different key than last time. Trust it only if you expected this."
        )
        XCTAssertEqual(titles(content), ["Cancel", "Trust New Key"])
    }

    func testAKeyVoiceMuxCannotReadCannotBeTrusted() {
        let content = panel(TerminalDisconnectReason(
            kind: .hostKey,
            message: "trust required",
            hostKeyChallenge: hostKeyChallenge(.unknown, key: "not-a-key")
        ))

        XCTAssertEqual(
            content.message, "VoiceMux couldn’t read the key lab.example.test offered, so it can’t be trusted."
        )
        XCTAssertNil(content.hostKey)
        XCTAssertEqual(titles(content), ["Cancel"])
    }

    /// A key VoiceMux can't read, or trust that changed while connecting, has no key to review; reconnecting asks
    /// again when there is one.
    func testAHostKeyFailureWithoutAKeyToReviewSaysSo() {
        for error in [
            TrustedHostStoreError.invalidHostKey,
            TrustedHostStoreError.staleHostKeyTrust(host: "lab.example.test"),
        ] {
            let content = panel(GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error))
            XCTAssertEqual(content.title, "Lost the connection", "\(error)")
            XCTAssertEqual(content.message, "VoiceMux couldn’t verify this server’s key.", "\(error)")
            XCTAssertNil(content.hostKey)
            XCTAssertEqual(titles(content), ["Reconnect"])
        }
    }

    /// Credentials the server turned down and a key made on this device that can't be used here are both fixed by
    /// updating them.
    func testFailedCredentialsOfferUpdatingThemWithoutBlamingTheServer() {
        for error: any Error in [Failure("Permission denied"), SecureEnclaveSSHError.keyUnusable] {
            let content = panel(GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error))

            XCTAssertEqual(content.title, "Sign-in refused", "\(error)")
            XCTAssertEqual(content.message, "Update the saved credentials to connect.", "\(error)")
            XCTAssertEqual(content.actions.map(\.kind), [.updateCredentials], "\(error)")
            XCTAssertEqual(titles(content), ["Update Credentials"], "\(error)")
        }
    }

    /// Tailscale's check ran out of time: retrying gets a new one, and the credentials aren't the problem.
    func testAnExpiredTailscaleVerificationOffersARetry() {
        let content = panel(GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            TailscaleSSHCheckError.verificationTimedOut
        ))

        XCTAssertEqual(content.title, "Verification Expired")
        XCTAssertEqual(content.message, "Tailscale verification wasn't completed in time.")
        XCTAssertEqual(titles(content), ["Try Again"])
        XCTAssertEqual(content.actions.first?.accessibilityIdentifier, "terminal.status.verificationExpired.retry")
    }

    func testAnUnreachableServerSaysWhatToCheck() {
        let content = panel(GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
            ChannelError.connectTimeout(.seconds(30))
        ))

        XCTAssertEqual(content.title, "Can’t reach the server")
        XCTAssertEqual(content.message, "Check the address, port, network or VPN. VoiceMux keeps trying.")
        XCTAssertEqual(titles(content), ["Try Again", "Edit Server"])
    }

    /// The terminal library closes a session on a tmux older than it supports; a reconnect would fail the
    /// same way, and a path to a newer tmux fixes it.
    func testATmuxTooOldIsTmuxUnavailable() {
        let content = panel(TmuxSessionController.CloseReason.unsupportedVersion("3.0a").terminalDisconnectReason)

        XCTAssertEqual(content.title, "tmux 3.0a is too old")
        XCTAssertEqual(content.message, "VoiceMux needs 3.1 or later.")
        XCTAssertEqual(titles(content), ["Try Again", "Set Path"])
    }

    func testALoginShellThatFailsShowsTheServersWords() {
        let content = panel(GhosttyTerminalDisconnectReasonClassifier.tmuxStartFailure(
            SSHTmuxControlTransportError.remoteExit(1, diagnostics: diagnostics("This account is currently not available.\n")),
            tmuxPath: nil
        ))

        XCTAssertEqual(content.title, "Lost the session")
        XCTAssertEqual(content.message, "The server closed the connection before tmux started.")
        XCTAssertEqual(content.detail, "This account is currently not available.")
        XCTAssertEqual(titles(content), ["Reconnect"])
    }

    /// The session is gone from the server: close it, or start a new one with its name. The live UI tests find this
    /// panel by its title, which hides its buttons' identifiers, and tap Restart to start their own session.
    func testASessionThatEndedOffersCloseAndRestart() {
        let content = panel(TmuxSessionController.DetachReason.sessionEnded.terminalDisconnectReason)

        XCTAssertEqual(content.title, "Session Ended")
        XCTAssertEqual(content.message, "main is no longer running on Lab.")
        XCTAssertEqual(titles(content), ["Close", "Restart"])
        XCTAssertEqual(content.actions.map(\.kind), [.close, .restart])
        XCTAssertEqual(content.actions.first?.isPrimary, true)
        XCTAssertFalse(TmuxSessionController.DetachReason.sessionEnded.terminalDisconnectReason.allowsAutomaticReconnect)
    }

    /// tmux ending the client is a lost connection: VoiceMux reconnects, which attaches if the session is still
    /// there.
    func testTmuxEndingTheClientReconnects() {
        for reason in [
            TmuxSessionController.DetachReason.serverExited(nil),
            .serverExited("too far behind"),
            .serverExited("server exited unexpectedly"),
        ] {
            let disconnect = reason.terminalDisconnectReason
            XCTAssertEqual(disconnect.kind, .transportIO, "\(reason)")
            XCTAssertTrue(disconnect.allowsAutomaticReconnect, "\(reason)")
            XCTAssertEqual(panel(disconnect).title, "Lost the connection")
        }
    }

    func testALostConnectionSaysSo() {
        let content = panel(TmuxSessionController.DetachReason.transportClosed.terminalDisconnectReason)

        XCTAssertEqual(content.title, "Lost the connection")
        XCTAssertEqual(content.message, "Reconnect to open the session again.")
        XCTAssertEqual(titles(content), ["Reconnect"])
    }

    /// What VoiceMux knows about its own failures goes to its diagnostics, not the screen.
    func testVoiceMuxsOwnFailuresDoNotShowTheirInternals() {
        let reasons: [TerminalDisconnectReason?] = [
            TmuxSessionController.DetachReason.channelAborted.terminalDisconnectReason,
            TmuxSessionController.DetachReason.outOfMemory.terminalDisconnectReason,
            GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
                SSHTmuxControlTransportError.controlSessionNoResponse(.seconds(15))
            ),
            GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(Failure("connection fizzled")),
            nil,
        ]
        for reason in reasons {
            let content = panel(reason)
            XCTAssertEqual(content.title, "Lost the session", String(describing: reason))
            XCTAssertEqual(content.message, "Reconnect to open it again.", String(describing: reason))
            XCTAssertNil(content.detail)
            XCTAssertEqual(titles(content), ["Reconnect"])
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static let validKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"

    private func hostKeyChallenge(_ kind: SSHHostKeyTrustChallenge.Kind, key: String) -> SSHHostKeyTrustChallenge {
        SSHHostKeyTrustChallenge(
            kind: kind,
            serverID: Self.server.id,
            host: "lab.example.test",
            trustedKeyType: nil,
            trustedOpenSSHPublicKey: nil,
            receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: key
        )
    }

    private func diagnostics(_ messages: String) -> SSHTmuxStartupDiagnostics {
        SSHTmuxStartupDiagnostics(
            stdoutByteCount: messages.utf8.count,
            stderrByteCount: 0,
            extendedDataByteCount: 0,
            stderrPreview: nil,
            extendedDataPreview: nil,
            startupOutputPreview: nil,
            messages: messages
        )
    }

    /// Every state names its kind with a glyph beside the title, and offers one primary action.
    func testEachStateHasAGlyphAndOnePrimaryAction() {
        let cases: [(TerminalDisconnectReason, String)] = [
            (TerminalDisconnectReason(kind: .authentication, message: "x"), "lock.trianglebadge.exclamationmark"),
            (TerminalDisconnectReason(kind: .serverUnreachable, message: "x"), "network.slash"),
            (TerminalDisconnectReason(kind: .serverUnreachable, message: "x", isOffline: true), "wifi.slash"),
            (TerminalDisconnectReason(kind: .backendUnavailable(.tmux), message: "x"), "terminal"),
            (TerminalDisconnectReason(kind: .sessionEnded, message: "x"), "stop.circle"),
            (TerminalDisconnectReason(kind: .verificationExpired, message: "x"), "clock.badge.exclamationmark"),
            (TerminalDisconnectReason(kind: .transportIO, message: "x"), "bolt.horizontal.circle"),
        ]
        for (reason, glyph) in cases {
            let content = panel(reason)
            XCTAssertEqual(content.systemImage, glyph, "\(reason.kind)")
            XCTAssertEqual(content.actions.filter(\.isPrimary).count, 1, "\(reason.kind)")
        }
        XCTAssertEqual(panel(nil).systemImage, "bolt.horizontal.circle")
    }
}
