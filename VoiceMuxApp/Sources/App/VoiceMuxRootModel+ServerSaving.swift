import Combine
import Foundation
import SwiftUI

// Saving the setup form's server: an edit's steps, and undoing its host key trust when it fails.
extension VoiceMuxRootModel {
    @discardableResult
    func saveAndConnect() async -> SavedServer.ID? {
        guard let setup = connectionSetup else { return nil }
        guard let action = beginSetupAction() else { return nil }
        defer { finishSetupAction(action) }

        switch setup.mode {
        case .editServer(let serverID, let reconnectWorkspaceID, let unsavedReconnect):
            await saveServer(
                setup,
                serverID: serverID,
                reconnectWorkspaceID: reconnectWorkspaceID,
                unsavedReconnect: unsavedReconnect,
                action: action
            )
            return nil

        case .editWorkspace(let serverID, let workspaceID):
            await saveWorkspace(
                setup,
                serverID: serverID,
                workspaceID: workspaceID,
                action: action
            )
            return nil

        case .newServer:
            return await saveNewServer(setup, action: action)

        case .newWorkspace(let serverID):
            await saveNewWorkspaceAndConnect(setup, serverID: serverID, action: action)
            return nil
        }
    }

    private func saveServer(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        reconnectWorkspaceID: SavedWorkspace.ID?,
        unsavedReconnect: SavedWorkspace?,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateServer(
            setup.draft,
            existingServerID: serverID
        ) {
        case .invalid(let validation):
            setConnectionSetup(setupWithValidation(validation, from: setup))

        case .valid(let submission):
            guard let edited = editedIdentity(from: submission, serverID: serverID, setup: setup, action: action)
            else { return }

            do {
                guard library.server(id: serverID) != nil else {
                    throw ConnectionProfileRepositoryError.missingServer(serverID)
                }

                invalidateSessionRefresh(for: serverID)
                // However this save ends, check the server's sessions again
                // against the profile it leaves saved. A check started during
                // the save would carry the old profile and be dropped as stale.
                // From saving the server until the library is reloaded, the
                // library still has the old profile, and a check would sign in
                // to the old address with the new credential. A save that ends
                // there leaves the app failed, and the next launch checks again.
                var libraryMatchesSavedServer = true
                defer {
                    invalidateSessionRefresh(for: serverID)
                    if libraryMatchesSavedServer {
                        refreshSessions(for: serverID)
                    }
                }
                let server = submission.savedServer(identityID: edited.credential.identity.id)
                cancelLibrarySSHPrewarm()
                guard try await persistEditedServer(
                    server,
                    edited: edited,
                    action: action,
                    libraryMatchesSavedServer: &libraryMatchesSavedServer
                ) else { return }
                guard let updatedSSHAuth = try await reloadAfterServerEdit(
                    server,
                    action: action,
                    libraryMatchesSavedServer: &libraryMatchesSavedServer
                ) else { return }
                try await reconnectAfterServerEdit(
                    server,
                    sshAuth: updatedSSHAuth,
                    reconnectWorkspaceID: reconnectWorkspaceID,
                    unsavedReconnect: unsavedReconnect,
                    action: action
                )
            } catch {
                failEditServerSave(error, serverID: serverID, action: action)
            }
        }
    }

    /// An edited server's identity and the credential it saves, and the identity it replaces.
    struct EditedIdentity {
        let credential: SSHIdentityCredentialPair
        let previous: SSHIdentity
    }

    /// The identity and credential `submission` saves for the server it edits. Nil when they can't be made: a
    /// private key that can't be read is shown on the setup, and anything else fails the save.
    private func editedIdentity(
        from submission: ValidatedTmuxServerDraft,
        serverID: SavedServer.ID,
        setup: ConnectionSetupState,
        action: SetupAction
    ) -> EditedIdentity? {
        do {
            guard let existingServer = library.server(id: serverID) else {
                throw ConnectionProfileRepositoryError.missingServer(serverID)
            }
            guard let identity = library.identity(id: existingServer.identityID) else {
                throw SSHAuthResolverError.missingIdentity(existingServer.identityID)
            }
            let credential = try makeUpdatedIdentityCredentialPair(
                from: submission,
                existingIdentity: identity
            )
            return EditedIdentity(credential: credential, previous: identity)
        } catch let error as SSHPrivateKeyInspectionError {
            setConnectionSetup(setupWithValidation(
                privateKeyValidation(from: error),
                from: setup
            ))
            return nil
        } catch {
            failEditServerSave(error, serverID: serverID, action: action)
            return nil
        }
    }

    /// Saves the edited credential, then its identity, then `server`, putting the credential and identity back if
    /// a later save fails or another setup action takes over. False when another action took over;
    /// `libraryMatchesSavedServer` goes false once `server` is saved, until the library is reloaded.
    private func persistEditedServer(
        _ server: SavedServer,
        edited: EditedIdentity,
        action: SetupAction,
        libraryMatchesSavedServer: inout Bool
    ) async throws -> Bool {
        let identityID = edited.credential.identity.id
        let previousCredential = try await dependencies.credentialStore.loadCredential(identityID: identityID)
        guard isCurrentSetupAction(action) else { return false }
        try await replaceCredential(edited.credential.credential, identityID: identityID)
        guard isCurrentSetupAction(action) else {
            await restoreCredential(previousCredential, identityID: identityID)
            return false
        }
        do {
            try await dependencies.profileRepository.saveIdentity(edited.credential.identity)
            guard isCurrentSetupAction(action) else {
                await restoreCredential(previousCredential, identityID: identityID)
                await restoreIdentity(edited.previous)
                return false
            }
            let previous = library.server(id: server.id)
            try await dependencies.profileRepository.saveServer(server)
            logger.log(.info, .settings, "server.edited", [
                "server_id": server.id.uuidString, "port": server.port,
                "host_changed": previous.map { $0.host != server.host || $0.port != server.port } ?? false,
                "live_sessions": activeSessions.filter { $0.target.server.id == server.id }.count,
            ])
            libraryMatchesSavedServer = false
            guard isCurrentSetupAction(action) else { return false }
            discardEditServerTrustSnapshot(setupID: action.setupID)
        } catch {
            await restoreCredential(previousCredential, identityID: identityID)
            await restoreIdentity(edited.previous)
            throw error
        }
        return true
    }

    /// Reloads the library with the saved `server`, then gives its active sessions and their prepared transports
    /// the server's new sign-in. The sign-in, or nil when another setup action took over.
    private func reloadAfterServerEdit(
        _ server: SavedServer,
        action: SetupAction,
        libraryMatchesSavedServer: inout Bool
    ) async throws -> ResolvedSSHAuth? {
        let library = try await dependencies.profileRepository.loadSnapshot()
        guard isCurrentSetupAction(action) else { return nil }
        updateLibrary(library)
        libraryMatchesSavedServer = true
        await loadCachedTmuxConfig(for: server)
        let updatedSSHAuth = try await resolveSSHAuth(for: server)
        guard isCurrentSetupAction(action) else { return nil }
        closePreparedTransports(forServerID: server.id)
        dependencies.closeIdleSSHConnections(forServerID: server.id)
        updateActiveSessions {
            VoiceMuxActiveSessionCollection.refreshServer(server, sshAuth: updatedSSHAuth, in: &$0)
        }
        refreshDisconnectedTerminalRuntimes(serverID: server.id)
        return updatedSSHAuth
    }

    /// Ends the setup and opens what it was for: the saved session it repairs, else a discovered session, which is
    /// then saved, else nothing.
    private func reconnectAfterServerEdit(
        _ server: SavedServer,
        sshAuth updatedSSHAuth: ResolvedSSHAuth,
        reconnectWorkspaceID: SavedWorkspace.ID?,
        unsavedReconnect: SavedWorkspace?,
        action: SetupAction
    ) async throws {
        guard let reconnectWorkspaceID else {
            finishSetupSession(action.setupID)
            if var workspace = unsavedReconnect {
                // A discovered session: activate, then save it as connect does for any discovered
                // open, so it shows in Recent Sessions and the terminal's repair buttons find it.
                workspace.lastOpenedAt = Date()
                activate(server: server, workspace: workspace, sshAuth: updatedSSHAuth)
                do {
                    try await dependencies.profileRepository.saveProfile(server: server, workspace: workspace)
                    updateLibrary(try await dependencies.profileRepository.loadSnapshot())
                } catch {
                    // The session is already active; failing to persist it must not tear it down.
                }
            } else {
                scheduleLibrarySSHPrewarm(snapshot: library)
            }
            return
        }

        guard var workspace = library.workspace(id: reconnectWorkspaceID) else {
            finishSetupSession(action.setupID)
            scheduleLibrarySSHPrewarm(snapshot: library)
            return
        }

        workspace.lastOpenedAt = Date()
        try await dependencies.profileRepository.saveWorkspace(workspace)
        guard isCurrentSetupAction(action) else { return }
        let reloadedLibrary = try await dependencies.profileRepository.loadSnapshot()
        guard isCurrentSetupAction(action) else { return }
        updateLibrary(reloadedLibrary)
        finishSetupSession(action.setupID)
        activate(
            server: server,
            workspace: workspace,
            sshAuth: updatedSSHAuth
        )
    }

    private func failEditServerSave(
        _ error: any Error,
        serverID: SavedServer.ID,
        action: SetupAction
    ) {
        guard isCurrentSetupAction(action) else { return }
        do {
            try restoreEditServerTrustSnapshot(
                for: serverID,
                setupID: action.setupID
            )
        } catch let restoreError {
            VoiceMuxLog.error(.settings, "trustedHost.restoreFailed", error: restoreError)
        }
        finishSetupSession(action.setupID)
        transitionToFailed(error)
    }

    func restoreEditServerTrustSnapshot(
        for serverID: SavedServer.ID,
        setupID: UUID
    ) throws {
        guard let snapshot = editServerTrustSnapshot,
              snapshot.setupID == setupID,
              snapshot.serverID == serverID else {
            return
        }
        try dependencies.trustedHostStore.restoreIdentity(
            snapshot.identity,
            for: serverID
        )
        editServerTrustSnapshot = nil
    }

    func discardEditServerTrustSnapshot(setupID: UUID) {
        guard editServerTrustSnapshot?.setupID == setupID else { return }
        editServerTrustSnapshot = nil
    }
}
