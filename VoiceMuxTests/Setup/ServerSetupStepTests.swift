@testable import VoiceMux
import XCTest

@MainActor
final class ServerSetupStepTests: XCTestCase {
    private func makeStep() -> (ServerSetupStep, VoiceMuxRootModel) {
        let model = makeRootModelFixture(servers: []).model
        let context = SetupContext(
            model: model, shortcutStore: ShortcutStore(repository: EmptyShortcutRepository()), environment: [:]
        )
        return (ServerSetupStep(context: context), model)
    }

    private let challenge = SSHHostKeyTrustChallenge(
        kind: .unknown, serverID: UUID(), host: "mac-mini.local", trustedKeyType: nil,
        trustedOpenSSHPublicKey: nil, receivedKeyType: "ssh-ed25519",
        receivedOpenSSHPublicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl",
        port: 22
    )

    func testAHostKeyIssueAsksToTrust() {
        var setup = VoiceMuxRootModel.ConnectionSetupState(draft: TmuxConnectionDraft(), mode: .newServer)
        XCTAssertNil(ServerSetupStep.issue(for: setup))
        setup.submissionIssue = .hostKeyTrustRequired(challenge)
        XCTAssertEqual(ServerSetupStep.issue(for: setup), .trust(challenge))
        setup.submissionIssue = .verificationFailed("The server rejected these credentials.")
        XCTAssertEqual(ServerSetupStep.issue(for: setup), .message("The server rejected these credentials."))
        setup.submissionIssue = nil
        setup.validation.host = "Host is required."
        XCTAssertEqual(ServerSetupStep.issue(for: setup), .message("Host is required."))
    }

    func testTheStepOwnsANewServerSetupInTheWizard() {
        let (step, model) = makeStep()
        step.begin()
        XCTAssertNotNil(model.connectionSetup)
        XCTAssertTrue(model.isConnectionSetupInWizard)
        XCTAssertFalse(step.isBlockedByAnotherSetup)
        let draft = model.connectionSetup?.draft
        XCTAssertTrue(
            draft?.secureEnclaveKey != nil || !(draft?.privateKeyPEM.isEmpty ?? true), "no key was made for the server"
        )
        XCTAssertEqual(draft?.authenticationKind, .privateKey)
    }

    func testAnotherSetupInProgressIsReported() {
        let (step, model) = makeStep()
        model.beginNewServer()
        step.begin()
        XCTAssertTrue(step.isBlockedByAnotherSetup)
        XCTAssertFalse(model.isConnectionSetupInWizard)
    }

    func testClosingTheWizardCancelsAnUnsavedServer() {
        let (step, model) = makeStep()
        step.begin()
        step.wizardClosed()
        XCTAssertNil(model.connectionSetup)
        XCTAssertFalse(model.isConnectionSetupInWizard)
    }

    /// Saved, the server is still being checked: Continue waits, busy, until the check rows are in.
    func testContinueWaitsForTheCheck() {
        XCTAssertEqual(ServerSetupStep.primary(isSaved: false, isChecked: false, isConnecting: false), .connect(busy: false))
        XCTAssertEqual(ServerSetupStep.primary(isSaved: false, isChecked: false, isConnecting: true), .connect(busy: true))
        XCTAssertEqual(ServerSetupStep.primary(isSaved: true, isChecked: false, isConnecting: false), .continue(busy: true))
        XCTAssertEqual(ServerSetupStep.primary(isSaved: true, isChecked: true, isConnecting: false), .continue(busy: false))
    }

    func testAKeyProblemClearsOnceTheFieldsChange() {
        let (step, _) = makeStep()
        step.begin()
        step.requestInstall()
        XCTAssertNotNil(step.keyProblem)
        step.update { $0.host = "mac-mini.local" }
        XCTAssertNil(step.keyProblem)
    }

    /// Settings keeps one step for its Server row: each focused run starts afresh.
    func testClosingTheWizardResetsTheStepForTheNextRun() {
        let (step, model) = makeStep()
        step.begin()
        step.requestInstall()
        step.wizardClosed()
        XCTAssertNil(step.keyProblem)
        step.begin()
        XCTAssertNotNil(model.connectionSetup)
        XCTAssertTrue(model.isConnectionSetupInWizard)
    }

    /// Skipped, or passed with Continue, the step lets go of its setup at once: voice and Add Server need it gone.
    func testLeavingTheStepCancelsAnUnsavedSetupAtOnce() {
        let (step, model) = makeStep()
        step.begin()
        step.stepConcluded(.skipped)
        XCTAssertNil(model.connectionSetup)
        XCTAssertFalse(model.isConnectionSetupInWizard)
        step.begin()
        XCTAssertNotNil(model.connectionSetup, "going back to the step didn't begin again")
    }

    /// Later steps in the same run (the tmux plugin's) open on the server step 1 connected.
    func testTheConnectedServerIsSharedWithTheRunsOtherSteps() {
        let (step, _) = makeStep()
        let laterStepsContext = step.context
        XCTAssertNil(laterStepsContext.run.connectedServerID)
        let id = UUID()
        step.recordConnected(id, name: "mac-mini")
        XCTAssertEqual(laterStepsContext.run.connectedServerID, id)
        XCTAssertEqual(step.connectedServerID, id)
        XCTAssertEqual(step.connectedServerName, "mac-mini")
        let other = SetupContext(model: step.context.model, shortcutStore: step.context.shortcutStore, environment: [:])
        XCTAssertNil(other.run.connectedServerID, "another run saw this run's server")
    }

    /// Connect saves the server, the control for the Close test below.
    func testConnectSavesTheServer() async {
        let (step, model) = makeStep()
        step.begin()
        step.update { $0.host = "mac-mini.local"; $0.username = "demo" }
        await step.connect()
        XCTAssertEqual(model.library.servers.count, 1, "Connect didn't save the server")
        XCTAssertNotNil(step.connectedServerID)
    }

    /// Connect tapped, then Close before the connect starts: Close isn't held off yet, and the save must not follow.
    func testACloseAheadOfAQueuedConnectStopsTheSave() async {
        let (step, model) = makeStep()
        step.begin()
        step.update { $0.host = "mac-mini.local"; $0.username = "demo" }
        let connect = Task { await step.connect() }
        step.wizardClosed()
        await connect.value
        XCTAssertTrue(model.library.servers.isEmpty, "the server was saved after the wizard closed")
        XCTAssertNil(step.connectedServerID)
        XCTAssertNil(model.connectionSetup)
    }

    func testDoneSummaryNamesTheServer() {
        XCTAssertEqual(ServerSetupStep.summary(name: "mac-mini", host: "mac-mini.local"), "mac-mini over SSH")
        XCTAssertEqual(ServerSetupStep.summary(name: " ", host: "mac-mini.local"), "mac-mini.local over SSH")
    }
}

private actor EmptyShortcutRepository: ShortcutRepository {
    func loadSnapshot() async throws -> ShortcutStoreSnapshot { ShortcutStoreSnapshot() }
    func saveSnapshot(_ snapshot: ShortcutStoreSnapshot) async throws {}
}
