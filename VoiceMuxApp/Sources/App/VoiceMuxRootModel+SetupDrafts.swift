import Combine
import Foundation
import SwiftUI

// Starting the connection setup form for a new or saved server or session, and editing its draft.
extension VoiceMuxRootModel {
    /// Begins adding a server, unless a setup is already open. `inWizard` marks it as the setup wizard's, which
    /// shows its own fields, so the shell doesn't show its Add Server sheet for it.
    @discardableResult
    func beginNewServer(inWizard: Bool = false) -> Bool {
        guard activeSetupAction == nil, currentSetupID == nil else { return false }
        currentSetupID = UUID()
        setConnectionSetupInWizard(inWizard)
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        setConnectionSetup(ConnectionSetupState(
            draft: TmuxConnectionDraft(),
            mode: .newServer
        ))
        return true
    }

    @discardableResult
    func beginNewWorkspace(for serverID: SavedServer.ID) -> Bool {
        guard activeSetupAction == nil, currentSetupID == nil else { return false }
        guard let server = library.server(id: serverID) else { return false }

        currentSetupID = UUID()
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        let backend = lastUsedBackend(on: serverID)
        let workspace = SavedWorkspace(
            serverID: serverID,
            backend: backend,
            sessionName: backend.defaultSessionName
        )
        setConnectionSetup(ConnectionSetupState(
            draft: TmuxConnectionDraft(server: server, workspace: workspace),
            mode: .newWorkspace(serverID)
        ))
        return true
    }

    /// A new session starts on the kind most recently opened on its server, else tmux.
    private func lastUsedBackend(on serverID: SavedServer.ID) -> SessionBackend {
        library.workspaces
            .filter { $0.serverID == serverID }
            .max { $0.lastOpenedAt < $1.lastOpenedAt }?
            .backend ?? .tmux
    }

    func beginEditServer(serverID: SavedServer.ID) async {
        await beginEditServer(serverID: serverID, reconnectWorkspaceID: nil)
    }

    func beginServerRepair(for workspaceID: SavedWorkspace.ID) async {
        guard let workspace = library.workspace(id: workspaceID) else {
            return
        }

        await beginEditServer(serverID: workspace.serverID, reconnectWorkspaceID: workspaceID)
    }

    func beginCredentialRepair(for workspaceID: SavedWorkspace.ID) async {
        guard let workspace = library.workspace(id: workspaceID) else {
            return
        }

        await beginEditServer(serverID: workspace.serverID, reconnectWorkspaceID: workspaceID)
    }

    func beginEditServer(
        serverID: SavedServer.ID,
        reconnectWorkspaceID: SavedWorkspace.ID?,
        unsavedReconnect: SavedWorkspace? = nil,
        credentialMissing: Bool = false
    ) async {
        guard activeSetupAction == nil, currentSetupID == nil else { return }
        guard let server = library.server(id: serverID) else { return }
        let setupID = UUID()
        currentSetupID = setupID
        editServerTrustSnapshot = nil

        let identity: SSHIdentity
        let credential: SSHCredential?
        do {
            (identity, credential) = try await loadDraftIdentityCredential(for: server)
        } catch {
            guard activeSetupAction == nil, currentSetupID == setupID else { return }
            finishSetupSession(setupID)
            transitionToFailed(error)
            return
        }
        guard activeSetupAction == nil, currentSetupID == setupID else { return }
        let workspace = reconnectWorkspaceID.flatMap { library.workspace(id: $0) }
            ?? unsavedReconnect
            ?? library.workspaces(for: serverID).first
            ?? SavedWorkspace(serverID: serverID, sessionName: "")
        do {
            editServerTrustSnapshot = EditServerTrustSnapshot(
                setupID: setupID,
                serverID: serverID,
                identity: try dependencies.trustedHostStore.identity(for: serverID)
            )
        } catch {
            finishSetupSession(setupID)
            transitionToFailed(error)
            return
        }
        cancelLibrarySSHPrewarm()
        setConnectionSetup(ConnectionSetupState(
            draft: TmuxConnectionDraft(
                server: server,
                workspace: workspace,
                identity: identity,
                credential: credential
            ),
            submissionIssue: credentialMissing ? .credentialMissing : nil,
            mode: .editServer(serverID, reconnectWorkspaceID: reconnectWorkspaceID, unsavedReconnect: unsavedReconnect)
        ))
    }

    func beginEditWorkspace(serverID: SavedServer.ID, workspaceID: SavedWorkspace.ID) async {
        guard activeSetupAction == nil, currentSetupID == nil else { return }
        guard
            let server = library.server(id: serverID),
            let workspace = library.workspace(id: workspaceID)
        else {
            return
        }

        currentSetupID = UUID()
        editServerTrustSnapshot = nil
        cancelLibrarySSHPrewarm()
        setConnectionSetup(ConnectionSetupState(
            draft: TmuxConnectionDraft(server: server, workspace: workspace),
            mode: .editWorkspace(serverID, workspaceID)
        ))
    }

    func updateDraft(_ mutation: (inout TmuxConnectionDraft) -> Void) {
        guard activeSetupAction == nil else { return }
        guard var setup = connectionSetup else { return }
        mutation(&setup.draft)
        setup.submissionIssue = nil
        setConnectionSetup(setup)
    }
}
