import XCTest
@testable import VoiceMux

/// What a server form says at its top when saving it failed, or when it opened because a saved credential is gone.
@MainActor
final class ConnectionSetupNoticeTests: XCTestCase {
    private func draft(_ kind: SSHAuthenticationKind) -> TmuxConnectionDraft {
        var draft = TmuxConnectionDraft()
        draft.displayName = "Studio"
        draft.authenticationKind = kind
        return draft
    }

    func testAFailedCheckSaysItCouldntAddTheServerAndWhy() {
        let notice = ConnectionSetupNotice(
            issue: .verificationFailed("Check the user and the password or key."), mode: .newServer,
            draft: draft(.password)
        )
        XCTAssertEqual(notice?.title, "Couldn’t add the server")
        XCTAssertEqual(notice?.line, "Check the user and the password or key.")
        XCTAssertEqual(notice?.severity, .error)
        XCTAssertEqual(notice?.offersTryAgain, true)
    }

    func testAnEditedServerThatFailsSaysItCouldntSave() {
        let notice = ConnectionSetupNotice(
            issue: .saveFailed, mode: .editServer(UUID(), reconnectWorkspaceID: nil, unsavedReconnect: nil),
            draft: draft(.password)
        )
        XCTAssertEqual(notice?.title, "Couldn’t save the server")
        XCTAssertEqual(notice?.line, "Your details are still here. Try again.")
    }

    func testAMissingPasswordIsAWarningNamingTheServer() {
        let notice = ConnectionSetupNotice(
            issue: .credentialMissing, mode: .editServer(UUID(), reconnectWorkspaceID: nil, unsavedReconnect: nil),
            draft: draft(.password)
        )
        XCTAssertEqual(notice?.title, "The saved password for Studio is missing")
        XCTAssertEqual(notice?.line, "Enter it to connect.")
        XCTAssertEqual(notice?.severity, .warning)
        XCTAssertEqual(notice?.offersTryAgain, false)
    }

    func testAMissingKeySaysKey() {
        let notice = ConnectionSetupNotice(
            issue: .credentialMissing, mode: .editServer(UUID(), reconnectWorkspaceID: nil, unsavedReconnect: nil),
            draft: draft(.privateKey)
        )
        XCTAssertEqual(notice?.title, "The saved key for Studio is missing")
        XCTAssertEqual(notice?.line, "Add it again to connect.")
    }

    func testAHostKeyStaysAnAlert() {
        let challenge = SSHHostKeyTrustChallenge(
            kind: .unknown, serverID: UUID(), host: "mac-mini.local", trustedKeyType: nil,
            trustedOpenSSHPublicKey: nil, receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: "ssh-ed25519 "
                + "AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl",
            port: 22
        )
        XCTAssertNil(
            ConnectionSetupNotice(issue: .hostKeyTrustRequired(challenge), mode: .newServer, draft: draft(.password))
        )
        XCTAssertNil(ConnectionSetupNotice(issue: nil, mode: .newServer, draft: draft(.password)))
    }

    /// A session whose saved key is gone opens Edit Server saying so; typing a new one clears it.
    func testEditServerForAMissingKeySaysSoUntilEdited() async {
        let identity = SSHIdentity(name: "Mac mini", authenticationKind: .privateKey)
        let server = SavedServer(
            displayName: "Mac mini", host: "mac-mini.local", username: "test", identityID: identity.id
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], identities: [identity])

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        XCTAssertEqual(harness.model.connectionSetup?.submissionIssue, .credentialMissing)
        harness.model.updateDraft { $0.privateKeyPEM = "-----BEGIN" }
        XCTAssertNil(harness.model.connectionSetup?.submissionIssue)
    }
}
