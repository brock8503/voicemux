import Combine
import Foundation
import SwiftUI

// Saving a new server from the setup form, once its sign-in is verified.
extension VoiceMuxRootModel {
    func saveNewServer(
        _ setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        switch TmuxConnectionDraftValidator.validateServer(
            setup.draft,
            existingServerID: nil
        ) {
        case .invalid(let validation):
            setConnectionSetup(setupWithValidation(validation, from: setup))
            return nil

        case .valid(let submission):
            let identityCredential: SSHIdentityCredentialPair
            do {
                identityCredential = try makeIdentityCredentialPair(from: submission)
            } catch {
                setConnectionSetup(setupWithValidation(
                    privateKeyValidation(from: error),
                    from: setup
                ))
                return nil
            }
            return await verifyAndPersistNewServer(
                submission,
                identityCredential: identityCredential,
                setup: setup,
                action: action
            )
        }
    }

    /// Checks the new server's SSH sign-in, then saves it; nil, with the form saying why, when either fails or the
    /// setup was left meanwhile.
    private func verifyAndPersistNewServer(
        _ submission: ValidatedTmuxServerDraft,
        identityCredential: SSHIdentityCredentialPair,
        setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        let identity = identityCredential.identity
        let server = submission.savedServer(identityID: identity.id)
        do {
            let sshAuth = try resolvedSSHAuth(
                from: submission,
                identityCredential: identityCredential
            )
            // Only SSH is checked: a server is valid before tmux is installed.
            try await dependencies.verifySSHAccess(
                for: target(
                    server: server,
                    workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
                    sshAuth: sshAuth
                )
            )
            guard isCurrentSetupAction(action) else { return nil }
            return await persistVerifiedNewServer(
                server,
                identityCredential: identityCredential,
                setup: setup,
                action: action
            )
        } catch is CancellationError {
            return nil
        } catch TrustedHostStoreError.hostKeyTrustRequired(let challenge) {
            guard isCurrentSetupAction(action) else { return nil }
            setConnectionSetup(setupWithSubmissionIssue(
                .hostKeyTrustRequired(challenge),
                from: setup
            ))
            return nil
        } catch {
            guard isCurrentSetupAction(action) else { return nil }
            VoiceMuxLog.warning(.settings, "server.verifyFailed", [:], error: error)
            setConnectionSetup(setupWithSubmissionIssue(
                .verificationFailed(Self.newServerVerificationMessage(for: error, host: submission.host)),
                from: setup
            ))
            return nil
        }
    }

    private func persistVerifiedNewServer(
        _ server: SavedServer,
        identityCredential: SSHIdentityCredentialPair,
        setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        let identity = identityCredential.identity
        var savedCredential = false
        var savedIdentity = false
        var savedServer = false
        do {
            if let credential = identityCredential.credential {
                try await dependencies.credentialStore.saveCredential(
                    credential,
                    identityID: identity.id
                )
                savedCredential = true
            }
            try await dependencies.profileRepository.saveIdentity(identity)
            savedIdentity = true
            try await dependencies.profileRepository.saveServer(server)
            savedServer = true
            logger.log(.info, .settings, "server.added", ["server_id": server.id.uuidString, "port": server.port])
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            guard isCurrentSetupAction(action) else { return nil }
            finishSetupSession(action.setupID)
            refreshSessions(for: server.id)
            scheduleLibrarySSHPrewarm(snapshot: library)
            return server.id
        } catch {
            if !savedServer && savedIdentity {
                do {
                    try await dependencies.profileRepository.deleteIdentity(id: identity.id)
                } catch {
                    VoiceMuxLog.warning(.settings, "server.identityCleanupFailed", error: error)
                }
            }
            if !savedServer {
                await cleanupCreatedCredential(identity, savedCredential: savedCredential)
                guard isCurrentSetupAction(action) else { return nil }
                VoiceMuxLog.error(.settings, "server.saveFailed", error: error)
                setConnectionSetup(setupWithSubmissionIssue(.saveFailed, from: setup))
                return nil
            }
            transitionToFailed(error)
            return nil
        }
    }
}
