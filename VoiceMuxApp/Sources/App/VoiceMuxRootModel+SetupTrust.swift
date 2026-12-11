import Combine
import Foundation
import SwiftUI

// The setup form's host keys, public key installation and cancelling.
extension VoiceMuxRootModel {
    var setupSessionID: UUID? {
        currentSetupID
    }

    func dismissSetupSubmissionIssue(
        _ issue: ConnectionSetupState.SubmissionIssue
    ) {
        guard activeSetupAction == nil,
              var setup = connectionSetup,
              setup.submissionIssue == issue else {
            return
        }
        setup.submissionIssue = nil
        setConnectionSetup(setup)
    }

    @discardableResult
    func trustNewServerHostKey(
        _ challenge: SSHHostKeyTrustChallenge,
        setupSessionID: UUID?
    ) -> Bool {
        guard activeSetupAction == nil,
              let setupSessionID,
              currentSetupID == setupSessionID,
              var setup = connectionSetup,
              setup.mode == .newServer,
              setup.draft.serverID == challenge.serverID,
              setup.submissionIssue == .hostKeyTrustRequired(challenge) else {
            return false
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            setup.submissionIssue = nil
            setConnectionSetup(setup)
            return true
        } catch {
            setup.submissionIssue = .verificationFailed(error.localizedDescription)
            setConnectionSetup(setup)
            return false
        }
    }

    func publicKeyInstallTarget(
        for draft: TmuxConnectionDraft
    ) throws -> SSHPublicKeyInstallTarget {
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw SSHPublicKeyInstallDraftError.invalidHost
        }
        guard let port = draft.resolvedPort else {
            throw SSHPublicKeyInstallDraftError.invalidPort
        }
        let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw SSHPublicKeyInstallDraftError.invalidUsername
        }
        let privateKey = draft.privateKeyCredential
        guard let inspection = try? privateKey.inspect() else {
            throw SSHPublicKeyInstallDraftError.invalidPrivateKey
        }

        return SSHPublicKeyInstallTarget(
            serverID: draft.serverID,
            host: host,
            port: port,
            username: username,
            privateKey: privateKey,
            publicKeyLine: inspection.publicKeyLine
        )
    }

    func preflightPublicKeyInstallation(
        _ draft: TmuxConnectionDraft,
        setupSessionID: UUID?
    ) async throws -> SSHPublicKeyPreflightOutcome {
        try requireSetupInstallerAccess(setupSessionID)
        return try await dependencies.publicKeyInstaller.preflight(
            publicKeyInstallTarget(for: draft)
        )
    }

    func appendPublicKey(
        _ draft: TmuxConnectionDraft,
        password: String,
        setupSessionID: UUID?
    ) async throws {
        try requireSetupInstallerAccess(setupSessionID)
        try await dependencies.publicKeyInstaller.append(
            publicKeyInstallTarget(for: draft),
            password: password
        )
    }

    func verifyPublicKeyInstallation(
        _ draft: TmuxConnectionDraft,
        setupSessionID: UUID?
    ) async throws {
        try requireSetupInstallerAccess(setupSessionID)
        try await dependencies.publicKeyInstaller.verify(
            publicKeyInstallTarget(for: draft)
        )
    }

    func trustSetupHostKey(
        _ challenge: SSHHostKeyTrustChallenge,
        setupSessionID: UUID?
    ) throws {
        try requireSetupInstallerAccess(setupSessionID)
        try dependencies.trustedHostStore.trustHostKey(challenge)
    }

    private func requireSetupInstallerAccess(_ setupSessionID: UUID?) throws {
        guard activeSetupAction == nil,
              let setupSessionID,
              currentSetupID == setupSessionID,
              connectionSetup != nil else {
            throw CancellationError()
        }
    }

    func cancelSetup() {
        guard let setup = connectionSetup else { return }
        guard let action = beginSetupAction() else { return }
        defer { finishSetupAction(action) }

        switch setup.mode {
        case .newServer:
            dependencies.closeIdleSSHConnections(forServerID: setup.draft.serverID)
            do {
                try dependencies.trustedHostStore.deleteIdentity(for: setup.draft.serverID)
            } catch {
                VoiceMuxLog.warning(.settings, "trustedHost.provisionalCleanupFailed", ["server_id": setup.draft.serverID.uuidString], error: error)
            }
        case .editServer(let serverID, _, _):
            do {
                try restoreEditServerTrustSnapshot(
                    for: serverID,
                    setupID: action.setupID
                )
            } catch {
                finishSetupSession(action.setupID)
                transitionToFailed(error)
                return
            }
        default:
            break
        }
        discardEditServerTrustSnapshot(setupID: action.setupID)
        finishSetupSession(action.setupID)
        if state == .library {
            scheduleLibrarySSHPrewarm(snapshot: library)
        }
    }
}
