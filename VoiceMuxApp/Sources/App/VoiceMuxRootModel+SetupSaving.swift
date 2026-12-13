import Combine
import Foundation
import SwiftUI

// The setup action and session a save runs in, and saving a session from the setup form.
extension VoiceMuxRootModel {
    func beginSetupAction() -> SetupAction? {
        guard activeSetupAction == nil, let currentSetupID else { return nil }
        let action = SetupAction(id: UUID(), setupID: currentSetupID)
        activeSetupAction = action
        setSetupActionInProgress(true)
        return action
    }

    func finishSetupAction(_ action: SetupAction) {
        guard activeSetupAction == action else { return }
        activeSetupAction = nil
        setSetupActionInProgress(false)
        guard currentSetupID == action.setupID else { return }
        guard connectionSetup != nil else {
            finishSetupSession(action.setupID)
            return
        }
    }

    func isCurrentSetupAction(_ action: SetupAction) -> Bool {
        activeSetupAction == action && currentSetupID == action.setupID
    }

    func finishSetupSession(_ setupID: UUID?) {
        guard currentSetupID == setupID else { return }
        setConnectionSetup(nil)
        currentSetupID = nil
        setConnectionSetupInWizard(false)
        if editServerTrustSnapshot?.setupID == setupID {
            editServerTrustSnapshot = nil
        }
    }

    func saveNewWorkspaceAndConnect(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateWorkspace(
            setup.draft,
            serverID: serverID,
            existingWorkspaceID: nil
        ) {
        case .invalid(let validation):
            setConnectionSetup(setupWithValidation(validation, from: setup))

        case .valid(let submission):
            do {
                guard let server = library.server(id: serverID) else {
                    finishSetupSession(action.setupID)
                    if state == .library {
                        scheduleLibrarySSHPrewarm(snapshot: library)
                    }
                    return
                }

                cancelLibrarySSHPrewarm()
                try await dependencies.profileRepository.saveWorkspace(submission.workspace)
                updateLibrary(try await dependencies.profileRepository.loadSnapshot())

                await loadCachedTmuxConfig(for: server)
                let sshAuth = try await resolveSSHAuth(for: server)

                finishSetupSession(action.setupID)
                activate(
                    server: server,
                    workspace: submission.workspace,
                    sshAuth: sshAuth,
                    opening: .create
                )
            } catch {
                transitionToFailed(error)
            }
        }
    }

    /// The menu renamed a session in tmux: its saved workspace takes tmux's name for it, so the session reattaches
    /// by that name, and so does the open session's target. A save that fails leaves the saved name as it was, logged;
    /// the open session keeps tmux's.
    func recordRenamedSession(_ id: SavedWorkspace.ID, to name: String) async {
        guard let workspace = adoptRenamedSessionName(id, to: name) else { return }
        await saveRenamedWorkspace(workspace)
    }

    /// tmux renamed an open session, from another client or this one. The open session's target takes the name now,
    /// before the save, so a reconnect that follows on main at once (tmux ending the client) reattaches by it.
    func followSessionRename(_ id: SavedWorkspace.ID, to name: String) {
        guard let workspace = adoptRenamedSessionName(id, to: name) else { return }
        Task { await saveRenamedWorkspace(workspace) }
    }

    /// The saved workspace under `name`, given to the open session's target; nil when it has that name already.
    private func adoptRenamedSessionName(_ id: SavedWorkspace.ID, to name: String) -> SavedWorkspace? {
        guard var workspace = library.workspace(id: id), workspace.sessionName != name else { return nil }
        workspace.sessionName = name
        updateActiveSessions { VoiceMuxActiveSessionCollection.refreshWorkspace(workspace, in: &$0) }
        return workspace
    }

    private func saveRenamedWorkspace(_ workspace: SavedWorkspace) async {
        do {
            try await dependencies.profileRepository.saveWorkspace(workspace)
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            updateActiveSessions { VoiceMuxActiveSessionCollection.refreshWorkspace(workspace, in: &$0) }
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.error(.app, "menu.renameSession.saveFailed", ["domain": nsError.domain, "code": nsError.code])
        }
    }

    func saveWorkspace(
        _ setup: ConnectionSetupState,
        serverID: SavedServer.ID,
        workspaceID: SavedWorkspace.ID,
        action: SetupAction
    ) async {
        guard isCurrentSetupAction(action) else { return }
        switch TmuxConnectionDraftValidator.validateWorkspace(
            setup.draft,
            serverID: serverID,
            existingWorkspaceID: workspaceID
        ) {
        case .invalid(let validation):
            setConnectionSetup(setupWithValidation(validation, from: setup))

        case .valid(let submission):
            do {
                cancelLibrarySSHPrewarm()
                var workspace = submission.workspace
                if let existing = library.workspace(id: workspaceID) {
                    workspace.lastOpenedAt = existing.lastOpenedAt
                }

                try await dependencies.profileRepository.saveWorkspace(workspace)
                updateLibrary(try await dependencies.profileRepository.loadSnapshot())
                closePreparedTransport(for: workspace.id)
                updateActiveSessions {
                    VoiceMuxActiveSessionCollection.refreshWorkspace(
                        workspace,
                        in: &$0
                    )
                }
                finishSetupSession(action.setupID)
                scheduleLibrarySSHPrewarm(snapshot: library)
            } catch {
                transitionToFailed(error)
            }
        }
    }

    func setupWithValidation(
        _ validation: TmuxConnectionDraftValidation,
        from setup: ConnectionSetupState
    ) -> ConnectionSetupState {
        var updated = setup
        updated.validation = validation
        updated.submissionIssue = nil
        return updated
    }

    func setupWithSubmissionIssue(
        _ issue: ConnectionSetupState.SubmissionIssue,
        from setup: ConnectionSetupState
    ) -> ConnectionSetupState {
        var updated = setup
        updated.submissionIssue = issue
        return updated
    }
}
