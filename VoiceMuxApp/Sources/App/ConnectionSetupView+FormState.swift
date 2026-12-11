import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ConnectionSetupView {
    /// Opens and closes Advanced. Its fields follow as rows of the same section, lined up with the form's other
    /// fields; a disclosure group would indent them as if they were nested.
    var advancedToggleRow: some View {
        Button {
            // The keyboard goes, so what opens isn't under it; `body` scrolls it into view.
            releaseKeyboard()
            withAnimation {
                // A collapse is ignored while a path's problem holds Advanced open, so correcting the
                // path doesn't close it mid-edit.
                isAdvancedExpanded = !isAdvancedShown || hasExecutablePathProblem
            }
        } label: {
            HStack {
                Text("Advanced")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(VoiceMuxFont.font(.footnote, weight: .bold))
                    .rotationEffect(.degrees(isAdvancedShown ? 90 : 0))
            }
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .accessibilityValue(isAdvancedShown ? "Expanded" : "Collapsed")
    }

    func submitIfPossible() {
        guard canSubmit else {
            Haptic.error()
            return
        }
        Haptic.tap()
        dismissKeyboard()
        onConnect()
    }

    var canSubmit: Bool {
        switch mode {
        case .newServer:
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: nil
            ) {
                return true
            }
            return false

        case .newWorkspace(let serverID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: nil
            ) {
                return true
            }
            return false

        case .editServer(let serverID, _, _):
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: serverID
            ) {
                return true
            }
            return false

        case .editWorkspace(let serverID, let workspaceID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: workspaceID
            ) {
                return true
            }
            return false
        }
    }

    /// The field a new server or session form focuses when it opens. Editing leaves the keyboard down, since a
    /// change can be anywhere in the form.
    var fieldFocusedOnOpen: Field? {
        switch mode {
        case .newServer:
            .displayName
        case .newWorkspace:
            .sessionName
        case .editServer, .editWorkspace:
            nil
        }
    }

    private var existingServerID: SavedServer.ID? {
        switch mode {
        case .newServer:
            return nil
        case .newWorkspace(let id):
            return id
        case .editServer(let id, _, _):
            return id
        case .editWorkspace(let id, _):
            return id
        }
    }

    private var existingWorkspaceID: SavedWorkspace.ID? {
        switch mode {
        case .newServer, .newWorkspace:
            return nil
        case .editServer(_, let reconnectWorkspaceID, _):
            return reconnectWorkspaceID
        case .editWorkspace(_, let id):
            return id
        }
    }

    var navigationTitle: String {
        switch mode {
        case .newServer:
            "New Server"
        case .newWorkspace:
            "New Session"
        case .editServer:
            "Edit Server"
        case .editWorkspace:
            "Edit Session"
        }
    }

    var showsEditableServerFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    var showsServerSummary: Bool {
        switch mode {
        case .newServer, .editServer:
            false
        case .newWorkspace:
            showsServerSummaryForNewSession
        case .editWorkspace:
            true
        }
    }

    var showsAuthenticationFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    var showsSessionFields: Bool {
        switch mode {
        case .newWorkspace, .editWorkspace:
            true
        case .newServer, .editServer:
            false
        }
    }

    /// What the server still needs while Add or Save is disabled; once it can be saved, what saving changes.
    var serverSectionFooter: String? {
        switch mode {
        case .newServer:
            isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft)
        case .editServer:
            (isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft))
                ?? "Changes apply the next time you connect."
        case .newWorkspace, .editWorkspace:
            nil
        }
    }

    var sessionSectionFooter: String {
        switch mode {
        case .newWorkspace:
            let naming = "Names a tmux session on this server. Reuse a name to attach to an existing session."
            guard let problem = backendProblems[draft.backend] else { return naming }
            let note = [problem.message(for: draft.backend), problem.detail].compactMap { $0 }
            return note.joined(separator: "\n") + "\n\n" + naming
        case .editWorkspace:
            return "Renaming applies the next time you connect."
        case .newServer, .editServer:
            return ""
        }
    }
}
