import Combine
import Foundation
import SwiftUI

// Saving a new or edited server from the setup form, and undoing an edit's host key trust when it fails.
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

    private func saveNewServer(
        _ setup: ConnectionSetupState,
        action: SetupAction
    ) async -> SavedServer.ID? {
        switch TmuxConnectionDraftValidator.validateServer(
            setup.draft,
            existingServerID: nil
        ) {
        case .invalid(let validation):
            connectionSetup = setupWithValidation(validation, from: setup)
            return nil

        case .valid(let submission):
            let identityCredential: SSHIdentityCredentialPair
            do {
                identityCredential = try makeIdentityCredentialPair(from: submission)
            } catch {
                connectionSetup = setupWithValidation(
                    privateKeyValidation(from: error),
                    from: setup
                )
                return nil
            }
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
                connectionSetup = setupWithSubmissionIssue(
                    .hostKeyTrustRequired(challenge),
                    from: setup
                )
                return nil
            } catch {
                guard isCurrentSetupAction(action) else { return nil }
                VoiceMuxLog.warning(.settings, "server.verifyFailed", [:], error: error)
                connectionSetup = setupWithSubmissionIssue(
                    .verificationFailed(Self.newServerVerificationMessage(for: error)),
                    from: setup
                )
                return nil
            }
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
                connectionSetup = setupWithSubmissionIssue(.saveFailed, from: setup)
                return nil
            }
            transitionToFailed(error)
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
            connectionSetup = setupWithValidation(validation, from: setup)

        case .valid(let submission):
            let updatedIdentityCredential: SSHIdentityCredentialPair
            let previousIdentity: SSHIdentity
            do {
                guard let existingServer = library.server(id: serverID) else {
                    throw ConnectionProfileRepositoryError.missingServer(serverID)
                }
                guard let identity = library.identity(id: existingServer.identityID) else {
                    throw SSHAuthResolverError.missingIdentity(existingServer.identityID)
                }
                previousIdentity = identity
                updatedIdentityCredential = try makeUpdatedIdentityCredentialPair(
                    from: submission,
                    existingIdentity: identity
                )
            } catch let error as SSHPrivateKeyInspectionError {
                connectionSetup = setupWithValidation(
                    privateKeyValidation(from: error),
                    from: setup
                )
                return
            } catch {
                failEditServerSave(error, serverID: serverID, action: action)
                return
            }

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
                let server = submission.savedServer(identityID: updatedIdentityCredential.identity.id)
                cancelLibrarySSHPrewarm()
                let previousCredential = try await dependencies.credentialStore.loadCredential(
                    identityID: updatedIdentityCredential.identity.id
                )
                guard isCurrentSetupAction(action) else { return }
                try await replaceCredential(
                    updatedIdentityCredential.credential,
                    identityID: updatedIdentityCredential.identity.id
                )
                guard isCurrentSetupAction(action) else {
                    await restoreCredential(
                        previousCredential,
                        identityID: updatedIdentityCredential.identity.id
                    )
                    return
                }
                do {
                    try await dependencies.profileRepository.saveIdentity(
                        updatedIdentityCredential.identity
                    )
                    guard isCurrentSetupAction(action) else {
                        await restoreCredential(
                            previousCredential,
                            identityID: updatedIdentityCredential.identity.id
                        )
                        await restoreIdentity(previousIdentity)
                        return
                    }
                    let previous = library.server(id: server.id)
                    try await dependencies.profileRepository.saveServer(server)
                    logger.log(.info, .settings, "server.edited", [
                        "server_id": server.id.uuidString, "port": server.port,
                        "host_changed": previous.map { $0.host != server.host || $0.port != server.port } ?? false,
                        "live_sessions": activeSessions.filter { $0.target.server.id == server.id }.count,
                    ])
                    libraryMatchesSavedServer = false
                    guard isCurrentSetupAction(action) else { return }
                    discardEditServerTrustSnapshot(setupID: action.setupID)
                } catch {
                    await restoreCredential(
                        previousCredential,
                        identityID: updatedIdentityCredential.identity.id
                    )
                    await restoreIdentity(previousIdentity)
                    throw error
                }
                let library = try await dependencies.profileRepository.loadSnapshot()
                guard isCurrentSetupAction(action) else { return }
                updateLibrary(library)
                libraryMatchesSavedServer = true
                await loadCachedTmuxConfig(for: server)
                let updatedSSHAuth = try await resolveSSHAuth(for: server)
                guard isCurrentSetupAction(action) else { return }
                closePreparedTransports(forServerID: server.id)
                dependencies.closeIdleSSHConnections(forServerID: server.id)
                VoiceMuxActiveSessionCollection.refreshServer(
                    server,
                    sshAuth: updatedSSHAuth,
                    in: &activeSessions
                )
                refreshDisconnectedTerminalRuntimes(serverID: server.id)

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
            } catch {
                failEditServerSave(error, serverID: serverID, action: action)
            }
        }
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
