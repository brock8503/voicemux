import XCTest
@testable import VoiceMux

/// Saving an edited server (`VoiceMuxRootModel.saveServer`) where nothing else pins what it leaves: a draft that
/// doesn't validate, a private key that can't be read, and a session to reconnect that went away meanwhile.
@MainActor
final class VoiceMuxRootModelServerSaveTests: XCTestCase {
    private struct Fixture {
        let harness: VoiceMuxRootModelHarness
        let server: SavedServer
        let identity: SSHIdentity
        let workspace: SavedWorkspace

        var model: VoiceMuxRootModel { harness.model }
    }

    private func makeFixture() async throws -> Fixture {
        let identity = SSHIdentity(name: "Build Host", authenticationKind: .password)
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder",
            identityID: identity.id
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], identities: [identity])
        try await harness.credentialStore.saveCredential(.password("demo-password"), identityID: identity.id)
        await harness.model.load()
        return Fixture(harness: harness, server: server, identity: identity, workspace: workspace)
    }

    /// The setup stays open with the draft's problem shown, and nothing is saved.
    func testADraftThatDoesNotValidateIsShownAndNothingIsSaved() async throws {
        let fixture = try await makeFixture()
        await fixture.model.beginEditServer(serverID: fixture.server.id)
        fixture.model.updateDraft { $0.host = " " }

        await fixture.model.saveAndConnect()

        let setup = try XCTUnwrap(fixture.model.connectionSetup, "the setup closed")
        XCTAssertNotNil(setup.validation.host)
        XCTAssertNil(setup.submissionIssue)
        XCTAssertFalse(fixture.model.isSetupActionInProgress)
        XCTAssertEqual(fixture.model.state, .library)
        let snapshot = try await fixture.harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.servers.map(\.host), ["build.example.test"])
        let credential = try await fixture.harness.credentialStore.loadCredential(identityID: fixture.identity.id)
        XCTAssertEqual(credential, .password("demo-password"))
    }

    /// A private key that can't be read is shown on the key field, and the identity and its password stay.
    func testAPrivateKeyThatCannotBeReadIsShownAndTheIdentityStays() async throws {
        let fixture = try await makeFixture()
        await fixture.model.beginEditServer(serverID: fixture.server.id)
        fixture.model.updateDraft { draft in
            draft.authenticationKind = .privateKey
            draft.privateKeyPEM = "not an OpenSSH private key"
        }

        await fixture.model.saveAndConnect()

        let setup = try XCTUnwrap(fixture.model.connectionSetup, "the setup closed")
        XCTAssertNotNil(setup.validation.privateKey)
        XCTAssertEqual(fixture.model.state, .library)
        let snapshot = try await fixture.harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.identities.map(\.authenticationKind), [.password])
        let credential = try await fixture.harness.credentialStore.loadCredential(identityID: fixture.identity.id)
        XCTAssertEqual(credential, .password("demo-password"))
    }

    /// Repairing a server for a session deleted while the save ran: the server is saved and the setup closes,
    /// with nothing opened.
    func testARepairWhoseSessionWentAwaySavesTheServerAndOpensNothing() async throws {
        let fixture = try await makeFixture()
        await fixture.model.beginServerRepair(for: fixture.workspace.id)
        fixture.model.updateDraft { $0.host = "reachable.example.test" }
        try await fixture.harness.profileRepository.deleteWorkspace(id: fixture.workspace.id)

        await fixture.model.saveAndConnect()

        XCTAssertNil(fixture.model.connectionSetup)
        XCTAssertFalse(fixture.model.isSetupActionInProgress)
        XCTAssertEqual(fixture.model.state, .library)
        XCTAssertEqual(fixture.model.activeSessions, [])
        XCTAssertEqual(fixture.model.library.servers.map(\.host), ["reachable.example.test"])
        XCTAssertNil(fixture.model.library.workspace(id: fixture.workspace.id))
    }
}
