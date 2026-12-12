import Foundation

// The model's own types: its screen state, the connection setup and its actions, and session refreshes.
extension VoiceMuxRootModel {
    struct SessionRefresh {
        let id: UUID
        let task: Task<Void, Never>
    }

    struct EditServerTrustSnapshot {
        let setupID: UUID
        let serverID: SavedServer.ID
        let identity: TrustedHostIdentity?
    }

    struct SetupAction: Equatable {
        let id: UUID
        let setupID: UUID
    }

    enum SetupMode: Equatable {
        case newServer
        case newWorkspace(SavedServer.ID)
        /// Fixing a server's sign-in, then connecting to the saved session `reconnectWorkspaceID`, or to
        /// `unsavedReconnect`, a session discovery found that isn't saved (and isn't saved by this either).
        case editServer(
            SavedServer.ID,
            reconnectWorkspaceID: SavedWorkspace.ID?,
            unsavedReconnect: SavedWorkspace? = nil
        )
        case editWorkspace(SavedServer.ID, SavedWorkspace.ID)

        var existingServerID: SavedServer.ID? {
            switch self {
            case .newServer:
                nil
            case .newWorkspace(let serverID), .editServer(let serverID, _, _), .editWorkspace(let serverID, _):
                serverID
            }
        }

        var existingWorkspaceID: SavedWorkspace.ID? {
            switch self {
            case .newServer, .newWorkspace, .editServer:
                nil
            case .editWorkspace(_, let workspaceID):
                workspaceID
            }
        }
    }

    struct ConnectionSetupState: Equatable {
        enum SubmissionIssue: Equatable {
            case hostKeyTrustRequired(SSHHostKeyTrustChallenge)
            case verificationFailed(String)
            case saveFailed
            /// Edit Server opened because the server's saved password or key is gone.
            case credentialMissing
        }

        var draft: TmuxConnectionDraft
        var validation: TmuxConnectionDraftValidation
        var submissionIssue: SubmissionIssue?
        let mode: SetupMode
        /// The draft as the setup began.
        let initialDraft: TmuxConnectionDraft

        init(
            draft: TmuxConnectionDraft,
            validation: TmuxConnectionDraftValidation = .empty,
            submissionIssue: SubmissionIssue? = nil,
            mode: SetupMode
        ) {
            self.draft = draft
            self.validation = validation
            self.submissionIssue = submissionIssue
            self.mode = mode
            self.initialDraft = draft
        }

        /// Whether closing the setup would throw away something entered since it began.
        var hasChanges: Bool { draft != initialDraft }
    }

    enum State: Equatable {
        case loading
        case library
        case terminal(SavedWorkspace.ID)
        case failed(String)
    }
}
