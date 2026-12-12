@testable import VoiceMux
import XCTest

final class ServerRowStatusTests: XCTestCase {
    private func failed(
        _ failure: ServerCheckFailure? = nil, problem: BackendProblem? = nil
    ) -> ServerSessionDiscovery {
        var state = SessionDiscoveryState(
            phase: .failed, lastSuccessfulSessions: nil, hostKeyChallenge: nil, problem: problem, executablePath: nil
        )
        state.failure = failure
        return ServerSessionDiscovery(tmux: state)
    }

    private func challenged(_ kind: SSHHostKeyTrustChallenge.Kind) -> ServerSessionDiscovery {
        let challenge = SSHHostKeyTrustChallenge(
            kind: kind, serverID: UUID(), host: "example.com", trustedKeyType: nil, trustedOpenSSHPublicKey: nil,
            receivedKeyType: "ssh-ed25519", receivedOpenSSHPublicKey: "ssh-ed25519 AAAA"
        )
        return ServerSessionDiscovery(tmux: SessionDiscoveryState(
            phase: .failed, lastSuccessfulSessions: nil, hostKeyChallenge: challenge, problem: nil, executablePath: nil
        ))
    }

    private func assert(
        _ discovery: ServerSessionDiscovery, _ severity: ErrorSeverity, _ short: String, line: UInt = #line
    ) {
        let expected = ServerRowStatus(severity: severity, short: short)
        XCTAssertEqual(ServerRowStatus.status(for: discovery), expected, line: line)
    }

    func testEachDiscoveryStateHasItsDotAndLine() {
        assert(failed(.unreachable), .error, "Can’t Reach")
        assert(failed(.offline), .warning, "Offline")
        assert(failed(.authentication), .error, "Sign-in Refused")
        assert(failed(.other), .warning, "Not Checked")
        assert(failed(), .warning, "Not Checked")
        assert(failed(problem: .notFound), .warning, "tmux Missing")
        assert(failed(problem: .unsupportedVersion("2.9")), .error, "tmux Too Old")
        assert(challenged(.changed), .error, "Key Changed")
        assert(challenged(.unknown), .warning, "Check Key")
    }

    func testAHealthyOrLoadingServerHasNone() {
        let loaded = SessionDiscoveryState(
            phase: .loaded, lastSuccessfulSessions: [], hostKeyChallenge: nil, problem: nil, executablePath: nil
        )
        let loading = SessionDiscoveryState(
            phase: .loading, lastSuccessfulSessions: nil, hostKeyChallenge: nil, problem: nil, executablePath: nil
        )
        XCTAssertNil(ServerRowStatus.status(for: ServerSessionDiscovery(tmux: loaded)))
        XCTAssertNil(ServerRowStatus.status(for: ServerSessionDiscovery(tmux: loading)))
        XCTAssertNil(ServerRowStatus.status(for: .idle))
    }
}
