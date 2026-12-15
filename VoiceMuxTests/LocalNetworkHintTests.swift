@preconcurrency import Citadel
import NIO
@testable import VoiceMux
import XCTest

/// iOS refuses a server on the home network until Local Network is allowed, and the refusal looks like nothing
/// answering. Where "Can't reach the server" shows for such a server, the terminal's repair panel and the add-server
/// alert say how to allow it, as the server page does; for any other server they read as before.
final class LocalNetworkHintTests: XCTestCase {
    private let nothingAnswered = ChannelError.connectTimeout(.seconds(10))

    private var unreachable: TerminalDisconnectReason {
        GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(nothingAnswered)
    }

    private func panel(_ reason: TerminalDisconnectReason, local: Bool) -> GhosttyRepairPanelContent {
        GhosttyRepairPanelContent(
            reason: reason, sessionName: "main", serverName: "Build Box", serverIsOnLocalNetwork: local
        )
    }

    private var hinted: String {
        "\(ErrorCopy.unreachable.fix) \(ErrorCopy.keepsTrying) \(ErrorCopy.localNetworkHint)"
    }

    func testThePanelForAHomeNetworkServerSaysToAllowLocalNetworkAndOpensSettings() {
        let content = panel(unreachable, local: true)
        XCTAssertEqual(content.title, ErrorCopy.unreachable.title)
        XCTAssertEqual(content.message, hinted)
        XCTAssertEqual(content.actions.map(\.kind), [.retry, .editServer, .openSettings])
        XCTAssertEqual(content.actions.last?.title, "Open Settings")
        XCTAssertEqual(content.actions.last?.accessibilityIdentifier, "terminal.status.unreachable.settings")
    }

    func testThePanelForAnyOtherServerReadsAsBefore() {
        let content = panel(unreachable, local: false)
        XCTAssertEqual(content.message, "\(ErrorCopy.unreachable.fix) \(ErrorCopy.keepsTrying)")
        XCTAssertEqual(content.actions.map(\.kind), [.retry, .editServer])
    }

    /// Offline or turned down, Local Network isn't the cause: no hint even on the home network.
    func testThePanelGivesNoHintForOtherFailures() {
        let offline = panel(
            TerminalDisconnectReason(kind: .serverUnreachable, message: "x", isOffline: true), local: true
        )
        XCTAssertEqual(offline.message, ErrorCopy.offline.fix)
        XCTAssertFalse(offline.actions.contains { $0.kind == .openSettings })

        let turnedDown = panel(
            GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(
                SSHClientError.allAuthenticationOptionsFailed
            ),
            local: true
        )
        XCTAssertEqual(turnedDown.message, ErrorCopy.credentialsRejected.fix)
        XCTAssertFalse(turnedDown.actions.contains { $0.kind == .openSettings })
    }

    /// Private and link-local IPs (v4 and v6), `.local` names and bare names get the hint; public addresses and
    /// names, Tailscale's 100.64/10 and loopback don't.
    func testTheAddServerAlertHintsForHomeNetworkAddressesOnly() {
        let local = ["10.0.0.5", "172.16.4.2", "192.168.1.20", "169.254.3.4", "fe80::1", "fd12::3"]
            + ["studio.local", "nas"]
        for host in local {
            XCTAssertEqual(
                VoiceMuxRootModel.newServerVerificationMessage(for: nothingAnswered, host: host),
                "\(ErrorCopy.unreachable.sentence) \(ErrorCopy.localNetworkHint)",
                host
            )
        }
        for host in ["example.com", "8.8.8.8", "100.101.102.103", "2001:db8::1", "localhost"] {
            XCTAssertEqual(
                VoiceMuxRootModel.newServerVerificationMessage(for: nothingAnswered, host: host),
                ErrorCopy.unreachable.sentence,
                host
            )
        }
    }

    func testTheAddServerAlertGivesNoHintWhenTheServerAnswered() {
        XCTAssertEqual(
            VoiceMuxRootModel.newServerVerificationMessage(
                for: SSHClientError.allAuthenticationOptionsFailed, host: "192.168.1.20"
            ),
            ErrorCopy.newCredentialsRejected.sentence
        )
    }
}
