import XCTest
@testable import VoiceMux

final class TmuxConnectionDraftValidatorTests: XCTestCase {
    func testNewDraftKeepsServerIDAcrossValidation() {
        var draft = validServerDraft()
        let expectedID = draft.serverID

        let first = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )
        draft.displayName = "Renamed"
        let second = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .valid(let firstServer) = first,
              case .valid(let secondServer) = second else {
            return XCTFail("expected valid server drafts")
        }
        XCTAssertEqual(firstServer.serverID, expectedID)
        XCTAssertEqual(secondServer.serverID, expectedID)
    }

    func testServerSubmitHintSaysWhatIsMissing() {
        var draft = TmuxConnectionDraft()
        draft.authenticationKind = .password
        XCTAssertEqual(
            TmuxConnectionDraftValidator.serverSubmitHint(draft),
            "Enter a name, a host, a user and a password."
        )

        draft = validServerDraft()
        XCTAssertNil(TmuxConnectionDraftValidator.serverSubmitHint(draft))

        draft.host = " "
        XCTAssertEqual(TmuxConnectionDraftValidator.serverSubmitHint(draft), "Enter a host.")

        draft.username = ""
        XCTAssertEqual(TmuxConnectionDraftValidator.serverSubmitHint(draft), "Enter a host and a user.")

        draft = validServerDraft()
        draft.port = "0"
        XCTAssertEqual(TmuxConnectionDraftValidator.serverSubmitHint(draft), "Port must be a number from 1 to 65535.")

        // A bad port no longer hides the rest.
        draft.username = ""
        XCTAssertEqual(
            TmuxConnectionDraftValidator.serverSubmitHint(draft),
            "Enter a user. Port must be a number from 1 to 65535."
        )

        // A host that can't be one says so, not "Enter a host".
        draft = validServerDraft()
        draft.host = "bad host!!"
        XCTAssertEqual(TmuxConnectionDraftValidator.serverSubmitHint(draft), TmuxConnectionDraft.hostHint)

        draft = validServerDraft()
        draft.tmuxExecutablePath = "tmux"
        XCTAssertEqual(
            TmuxConnectionDraftValidator.serverSubmitHint(draft),
            "Enter an absolute path beginning with /."
        )
    }

    func testHostsAreNamesOrAddresses() {
        for host in ["example.com", "my-mac.local", "192.168.1.10", "fe80::1", "[fe80::1%en0]", "tail_scale"] {
            XCTAssertTrue(TmuxConnectionDraft.isPlausibleHost(host), host)
        }
        for host in ["bad host", "host!", "me@example.com", "example.com:22/x", ""] {
            XCTAssertFalse(TmuxConnectionDraft.isPlausibleHost(host), host)
        }
    }

    /// The fields take what they can hold: no space in a host, nothing but digits in a port.
    func testTheHostAndPortFieldsKeepOnlyWhatTheyCanHold() {
        XCTAssertEqual(TmuxConnectionDraft.hostInput(" my host\t"), "myhost")
        XCTAssertEqual(TmuxConnectionDraft.portInput("99999x"), "99999")
        XCTAssertEqual(TmuxConnectionDraft.portInput("2-2\u{0662}"), "22", "ASCII digits only")
    }

    func testTmuxExecutablePathProblem() {
        XCTAssertNil(TmuxConnectionDraftValidator.executablePathProblem(""))
        XCTAssertNil(TmuxConnectionDraftValidator.executablePathProblem("   "))
        XCTAssertNil(TmuxConnectionDraftValidator.executablePathProblem(" /opt/homebrew/bin/tmux "))
        XCTAssertEqual(
            TmuxConnectionDraftValidator.executablePathProblem("tmux"),
            "Enter an absolute path beginning with /."
        )
        XCTAssertEqual(
            TmuxConnectionDraftValidator.executablePathProblem("~/bin/tmux"),
            "Enter an absolute path beginning with /."
        )
        XCTAssertEqual(
            TmuxConnectionDraftValidator.executablePathProblem("/usr/bin/\ntmux"),
            "Executable path contains invalid characters."
        )

        var draft = validServerDraft()
        draft.tmuxExecutablePath = "~/bin/tmux"
        guard case .invalid(let validation) = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        ) else {
            return XCTFail("expected an invalid server draft")
        }
        XCTAssertEqual(validation.tmuxExecutablePath, "Enter an absolute path beginning with /.")
    }

    func testDraftFromSavedServerUsesSavedServerID() {
        let server = SavedServer(
            displayName: "Host",
            host: "host.example",
            username: "demo",
            identityID: UUID()
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "main")

        let draft = TmuxConnectionDraft(server: server, workspace: workspace)

        XCTAssertEqual(draft.serverID, server.id)
    }

    /// A new server's Port field starts empty, showing 22 as its placeholder, and empty saves as 22.
    func testAnEmptyPortIs22() {
        XCTAssertEqual(TmuxConnectionDraft().port, "")
        var draft = TmuxConnectionDraft()
        draft.displayName = "Example Server"
        draft.host = "server.example.com"
        draft.username = "demo"
        draft.password = "demo-password"
        draft.sessionName = "base"
        XCTAssertEqual(draft.resolvedPort, 22)

        guard case .valid(let submission) = TmuxConnectionDraftValidator.validate(
            draft, existingServerID: nil, existingWorkspaceID: nil
        ) else {
            return XCTFail("an empty port didn't validate")
        }
        XCTAssertEqual(submission.server.port, 22)

        draft.port = " 2222 "
        XCTAssertEqual(draft.resolvedPort, 2222)
        draft.port = "ssh"
        XCTAssertNil(draft.resolvedPort)
    }

    /// Editing a server on 22 leaves the field to its placeholder; another port is shown as typed.
    func testEditingAServerShowsOnlyAPortOtherThan22() {
        let workspace = SavedWorkspace(serverID: UUID(), backend: .tmux, sessionName: "main")
        let usual = SavedServer(displayName: "A", host: "a.test", username: "u", identityID: UUID())
        XCTAssertEqual(TmuxConnectionDraft(server: usual, workspace: workspace).port, "")
        let other = SavedServer(displayName: "B", host: "b.test", port: 2222, username: "u", identityID: UUID())
        XCTAssertEqual(TmuxConnectionDraft(server: other, workspace: workspace).port, "2222")
    }

    func testValidDraftProducesServerDraftWorkspaceAndPassword() {
        var draft = TmuxConnectionDraft()
        draft.displayName = "Example Server"
        draft.host = "server.example.com"
        draft.port = "22"
        draft.username = "demo"
        draft.password = "demo-password"
        draft.tmuxExecutablePath = "  /home/demo/.local/share/mise/shims/tmux  "
        draft.sessionName = "base"

        let result = TmuxConnectionDraftValidator.validate(
            draft,
            existingServerID: nil,
            existingWorkspaceID: nil
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid submission")
            return
        }

        XCTAssertEqual(submission.server.displayName, "Example Server")
        XCTAssertEqual(submission.server.host, "server.example.com")
        XCTAssertEqual(submission.server.port, 22)
        XCTAssertEqual(submission.server.username, "demo")
        XCTAssertEqual(
            submission.server.tmuxExecutablePath,
            "/home/demo/.local/share/mise/shims/tmux"
        )
        XCTAssertEqual(
            submission.server.savedServer(identityID: UUID()).tmuxExecutablePath,
            "/home/demo/.local/share/mise/shims/tmux"
        )
        XCTAssertEqual(submission.workspace.serverID, submission.server.serverID)
        XCTAssertEqual(submission.workspace.sessionName, "base")
        XCTAssertEqual(submission.server.credential, .password("demo-password"))
    }

    func testValidDraftReusesExistingIDs() throws {
        let serverID = UUID()
        let workspaceID = UUID()
        var draft = TmuxConnectionDraft()
        draft.displayName = "Build Host"
        draft.host = "build.example.test"
        draft.port = "2222"
        draft.username = "builder"
        draft.password = "demo-password"
        draft.sessionName = "work"

        let result = TmuxConnectionDraftValidator.validate(
            draft,
            existingServerID: serverID,
            existingWorkspaceID: workspaceID
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid submission")
            return
        }

        XCTAssertEqual(submission.server.serverID, serverID)
        XCTAssertEqual(submission.workspace.id, workspaceID)
        XCTAssertEqual(submission.workspace.serverID, serverID)
    }

    func testInvalidDraftReportsFieldFailures() {
        let result = TmuxConnectionDraftValidator.validate(
            TmuxConnectionDraft(),
            existingServerID: nil,
            existingWorkspaceID: nil
        )

        guard case .invalid(let validation) = result else {
            XCTFail("expected invalid submission")
            return
        }

        XCTAssertNotNil(validation.displayName)
        XCTAssertNotNil(validation.host)
        XCTAssertNotNil(validation.username)
        XCTAssertNotNil(validation.password)
        XCTAssertNotNil(validation.sessionName)
    }

    func testInvalidConnectionDraftReportsServerAndSessionFailuresTogether() {
        var draft = TmuxConnectionDraft()
        draft.sessionName = ""

        let result = TmuxConnectionDraftValidator.validate(
            draft,
            existingServerID: nil,
            existingWorkspaceID: nil
        )

        guard case .invalid(let validation) = result else {
            XCTFail("expected invalid submission")
            return
        }

        XCTAssertNotNil(validation.displayName)
        XCTAssertNotNil(validation.host)
        XCTAssertNotNil(validation.username)
        XCTAssertNotNil(validation.password)
        XCTAssertNotNil(validation.sessionName)
    }

    func testServerDraftValidationDoesNotRequireSessionName() {
        let serverID = UUID()
        var draft = TmuxConnectionDraft()
        draft.displayName = "Laptop"
        draft.host = "laptop.example.com"
        draft.port = "22"
        draft.username = "demo"
        draft.password = "demo-password"
        draft.sessionName = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: serverID
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid server submission")
            return
        }

        XCTAssertEqual(submission.serverID, serverID)
        XCTAssertEqual(submission.displayName, "Laptop")
        XCTAssertNil(submission.tmuxExecutablePath)
        XCTAssertEqual(submission.credential, .password("demo-password"))
    }

    func testServerDraftRejectsInvalidTmuxExecutablePaths() {
        for path in [
            "~/.local/share/mise/shims/tmux",
            "/usr/local/bin/tmux\nwhoami",
            "/usr/local/bin/tmux\0",
        ] {
            var draft = validServerDraft()
            draft.tmuxExecutablePath = path

            let result = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: nil
            )

            guard case .invalid(let validation) = result else {
                XCTFail("expected invalid server submission for \(path.debugDescription)")
                continue
            }

            XCTAssertNotNil(validation.tmuxExecutablePath)
        }
    }

    func testConnectionDraftLoadsSavedTmuxExecutablePathForEditing() {
        let server = SavedServer(
            displayName: "Laptop",
            host: "laptop.example.com",
            username: "demo",
            identityID: UUID(),
            tmuxExecutablePath: "/opt/tmux/bin/tmux"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "ops")

        let draft = TmuxConnectionDraft(server: server, workspace: workspace)

        XCTAssertEqual(draft.tmuxExecutablePath, "/opt/tmux/bin/tmux")
    }

    /// The server's "Use this server's tmux config" switch is kept through an edit, and is on for a new server.
    func testUsesTmuxConfigSurvivesTheDraft() throws {
        XCTAssertTrue(TmuxConnectionDraft().usesTmuxConfig)
        guard case .valid(let fresh) = TmuxConnectionDraftValidator.validateServer(
            validServerDraft(),
            existingServerID: nil
        ) else { return XCTFail("expected a valid draft") }
        XCTAssertTrue(fresh.savedServer(identityID: UUID()).usesTmuxConfig)

        let server = SavedServer(
            displayName: "Laptop",
            host: "laptop.example.com",
            username: "demo",
            identityID: UUID(),
            usesTmuxConfig: false
        )
        var draft = TmuxConnectionDraft(server: server, workspace: SavedWorkspace(serverID: server.id, sessionName: ""))
        XCTAssertFalse(draft.usesTmuxConfig)
        draft.password = "demo-password"
        guard case .valid(let edited) = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: server.id
        ) else { return XCTFail("expected a valid draft") }
        XCTAssertFalse(edited.savedServer(identityID: server.identityID).usesTmuxConfig)
    }

    func testValidPrivateKeyDraftProducesPrivateKeyCredential() {
        var draft = validServerDraft()
        draft.authenticationKind = .privateKey
        draft.privateKeyPEM = Self.ed25519Key
        draft.password = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid server submission")
            return
        }

        XCTAssertEqual(
            submission.credential,
            .privateKey(SSHPrivateKeyCredential(privateKeyPEM: Self.ed25519Key))
        )
    }

    func testValidNoneDraftProducesNoneCredentialWithoutPasswordOrKey() {
        var draft = validServerDraft()
        draft.authenticationKind = .none
        draft.password = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid server submission")
            return
        }

        XCTAssertEqual(submission.credential, .none)
    }

    func testPrivateKeyDraftRejectsInvalidKeyText() {
        var draft = validServerDraft()
        draft.authenticationKind = .privateKey
        draft.privateKeyPEM = "not a private key"
        draft.password = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .invalid(let validation) = result else {
            XCTFail("expected invalid server submission")
            return
        }

        XCTAssertEqual(validation.privateKey, "Import an OpenSSH private key.")
    }

    func testEncryptedPrivateKeyDraftRequiresPassphrase() {
        var draft = validServerDraft()
        draft.authenticationKind = .privateKey
        draft.privateKeyPEM = Self.encryptedEd25519Key
        draft.password = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .invalid(let validation) = result else {
            XCTFail("expected invalid server submission")
            return
        }

        XCTAssertEqual(validation.privateKeyPassphrase, "Passphrase is required for encrypted private keys.")
    }

    func testEncryptedPrivateKeyDraftAcceptsPassphrase() {
        var draft = validServerDraft()
        draft.authenticationKind = .privateKey
        draft.privateKeyPEM = Self.encryptedEd25519Key
        draft.privateKeyPassphrase = "secret"
        draft.password = ""

        let result = TmuxConnectionDraftValidator.validateServer(
            draft,
            existingServerID: nil
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid server submission")
            return
        }

        XCTAssertEqual(
            submission.credential,
            .privateKey(
                SSHPrivateKeyCredential(
                    privateKeyPEM: Self.encryptedEd25519Key,
                    passphrase: "secret"
                )
            )
        )
    }

    func testWorkspaceDraftValidationOnlyRequiresSessionName() {
        let serverID = UUID()
        let workspaceID = UUID()
        var draft = TmuxConnectionDraft()
        draft.sessionName = "ops"

        let result = TmuxConnectionDraftValidator.validateWorkspace(
            draft,
            serverID: serverID,
            existingWorkspaceID: workspaceID
        )

        guard case .valid(let submission) = result else {
            XCTFail("expected valid workspace submission")
            return
        }

        XCTAssertEqual(submission.workspace.id, workspaceID)
        XCTAssertEqual(submission.workspace.serverID, serverID)
        XCTAssertEqual(submission.workspace.sessionName, "ops")
    }

    private func validServerDraft() -> TmuxConnectionDraft {
        var draft = TmuxConnectionDraft()
        draft.displayName = "Laptop"
        draft.host = "laptop.example.com"
        draft.port = "22"
        draft.username = "demo"
        draft.password = "demo-password"
        return draft
    }

    private static let encryptedEd25519Key = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABD87oA8AF
    9fpLEAQtTWMZZwAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIIuwDbwcjxPpUNPA
    PkZgyQ9jnCXaboZMHs+AWOqtGxO0AAAAoA9no2kroZ7q7MIpSQ6+Gs5N/KMrm/eFRfWf4K
    iLGRTczk+WQycDp1YidTw8kH9IwJle5ulywHf+5iLCVaolx8vYErJfKsJ1DRRx0qMzZObI
    AHd8pT6MnuDISadNzI+lZgn1dbCZ6/aWPVFO3pFpmREscRgolzFcvSOtLiT/5U1wWUhwPo
    KGvU4Tmf5I5hGQCbKhx4g4z7aJfILg2ErdGPQ=
    -----END OPENSSH PRIVATE KEY-----
    """

    private static let ed25519Key = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACA6y4Nl6dWkC0PdxZrJ6S7aYcmBpy9RytK9V0Xz7eIwVQAAAJj3zGE298xh
    NgAAAAtzc2gtZWQyNTUxOQAAACA6y4Nl6dWkC0PdxZrJ6S7aYcmBpy9RytK9V0Xz7eIwVQ
    AAAEB6gaBHbjL56VCVbX8Es1jVLdoaQnikXUxM3SAV105ghzrLg2Xp1aQLQ93FmsnpLtph
    yYGnL1HK0r1XRfPt4jBVAAAAEnJlbXV4LXRlc3QtZml4dHVyZQECAw==
    -----END OPENSSH PRIVATE KEY-----
    """
}
