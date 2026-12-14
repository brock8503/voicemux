import Combine
import Foundation
import SwiftUI

// Connecting to, showing, reconnecting and disconnecting active sessions.
extension VoiceMuxRootModel {
    /// `quietly`, for a reopen nobody tapped: a credential missing or unreadable stays on Home with a warning, rather
    /// than opening Edit Server or the failure screen.
    func connect(to workspaceID: SavedWorkspace.ID, quietly: Bool = false) async {
        guard
            let workspace = library.workspace(id: workspaceID),
            let server = library.server(id: workspace.serverID)
        else {
            GhosttyRuntimeTrace.flowEnd(
                sessionOpenFlowID(workspaceID),
                event: "model.connect.missingProfile",
                fields: ["workspaceID": workspaceID.uuidString]
            )
            return
        }

        await connect(server: server, workspace: workspace, quietly: quietly)
    }

    /// Opens a session that discovery found on a server, through its saved session if there is one.
    func connectToDiscoveredSession(
        _ locator: SessionLocator,
        on serverID: SavedServer.ID
    ) async {
        guard !locator.name.isEmpty,
              let server = library.server(id: serverID) else {
            return
        }
        let workspace = library.workspaces(for: serverID).first {
            $0.locator == locator
        } ?? SavedWorkspace(serverID: serverID, backend: locator.backend, sessionName: locator.name)
        await connect(server: server, workspace: workspace)
    }

    private func connect(
        server: SavedServer,
        workspace: SavedWorkspace,
        quietly: Bool = false
    ) async {
        let workspaceID = workspace.id
        let flow = sessionOpenFlowID(workspaceID)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.connect.begin",
            fields: ["workspaceID": workspaceID.uuidString]
        )
        cancelSessionRefreshForInteractiveConnection(serverID: server.id)

        let sshAuth: ResolvedSSHAuth
        do {
            sshAuth = try await resolveSSHAuth(for: server)
        } catch where quietly {
            VoiceMuxLog.warning(.app, "reopen.credentialUnavailable", ["server_id": server.id.uuidString], error: error)
            return
        } catch SSHAuthResolverError.missingCredential {
            // Without its saved key the server needs another one, which Edit Server takes, then connects.
            let isSaved = library.workspace(id: workspaceID) != nil
            await beginEditServer(
                serverID: server.id,
                reconnectWorkspaceID: isSaved ? workspaceID : nil,
                unsavedReconnect: isSaved ? nil : workspace, credentialMissing: true
            )
            return
        } catch {
            GhosttyRuntimeTrace.flowEnd(
                flow,
                event: "model.connect.authResolutionFailed",
                fields: [
                    "workspaceID": workspaceID.uuidString,
                    "server": server.displayName,
                    "error": String(describing: error),
                ]
            )
            transitionToFailed(error)
            return
        }

        var openedWorkspace = workspace
        openedWorkspace.lastOpenedAt = Date()
        await loadCachedTmuxConfig(for: server)

        // Activate before the bookkeeping so the screen builds while
        // lastOpenedAt is saved and the library reloads. The awaits stay
        // sequential in this call so a later delete or edit cannot interleave
        // with a dangling save and resurrect a removed profile.
        activate(server: server, workspace: openedWorkspace, sshAuth: sshAuth)

        await saveOpenedWorkspace(openedWorkspace, server: server, flow: flow)
    }

    /// Saves the opened session's last-opened time and reloads the library, once the session is already active; a
    /// failure leaves the session open.
    private func saveOpenedWorkspace(_ openedWorkspace: SavedWorkspace, server: SavedServer, flow: String) async {
        do {
            try await dependencies.profileRepository.saveProfile(server: server, workspace: openedWorkspace)
            GhosttyRuntimeTrace.flowEvent(
                flow,
                event: "model.connect.profileSaved",
                fields: [
                    "server": server.displayName,
                    "session": openedWorkspace.sessionName,
                ]
            )
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            GhosttyRuntimeTrace.flowEvent(flow, event: "model.connect.libraryReloaded")
        } catch {
            // The session is already active; failing to persist
            // bookkeeping must not tear it down.
            GhosttyRuntimeTrace.flowEvent(
                flow,
                event: "model.connect.profileSaveFailed",
                fields: ["error": String(describing: error)]
            )
        }
    }

    func showActiveSession(_ id: SavedWorkspace.ID) {
        GhosttyRuntimeTrace.flowEvent(
            sessionShowFlowID(id),
            event: "model.showActiveSession.begin",
            fields: ["workspaceID": id.uuidString]
        )
        guard VoiceMuxActiveSessionCollection.containsWorkspace(id, in: activeSessions) else {
            GhosttyRuntimeTrace.flowEnd(
                sessionShowFlowID(id),
                event: "model.showActiveSession.missing",
                fields: ["workspaceID": id.uuidString]
            )
            setState(.library)
            return
        }

        if VoiceMuxActiveSessionCollection.session(id, in: activeSessions)?.runtimeState.disconnectedReason != nil {
            reconnectActiveSession(id, source: .activeSessionTap)
            GhosttyRuntimeTrace.flowEnd(
                sessionShowFlowID(id),
                event: "model.showActiveSession.reconnect",
                fields: ["workspaceID": id.uuidString]
            )
            return
        }

        setState(.terminal(id))
        GhosttyRuntimeTrace.flowEnd(
            sessionShowFlowID(id),
            event: "model.showActiveSession.end",
            fields: ["workspaceID": id.uuidString]
        )
    }

    /// Why a reconnect didn't start.
    enum ReconnectError: LocalizedError {
        /// The session isn't open any more.
        case sessionNotOpen

        var errorDescription: String? { "The session to reconnect isn't open." }
    }

    func trustHostKeyAndReconnect(_ id: SavedWorkspace.ID) {
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let challenge = session.runtimeState.disconnectedReason?.hostKeyChallenge else {
            return
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            reconnectActiveSession(id, source: .manualButton)
        } catch {
            transitionToFailed(error)
        }
    }

    @discardableResult
    /// A server that couldn't be reached while the phone had no usable network: the reason says so, for the
    /// panel to name the network rather than the server.
    static func markingOffline(_ update: TerminalRuntimeStateUpdate, isNetworkUsable: Bool) -> TerminalRuntimeStateUpdate {
        guard !isNetworkUsable, case .disconnected(var reason) = update.state, reason.kind == .serverUnreachable,
              !reason.isOffline else { return update }
        reason.isOffline = true
        return TerminalRuntimeStateUpdate(
            workspaceID: update.workspaceID, instanceID: update.instanceID, state: .disconnected(reason),
            source: update.source
        )
    }

    /// The network is usable again after a change: the session on screen, if it lost its connection or couldn't
    /// reach its server, reconnects now rather than waiting for a tap.
    func networkBecameUsable() {
        guard connectionSetup == nil, case .terminal(let id) = state,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let reason = session.runtimeState.disconnectedReason, reason.allowsForegroundReconnect else { return }
        VoiceMuxLog.info(.reconnect, "network.back", [
            "session": VoiceMuxReconnectLog.sessionTag(id), "was": "\(reason.kind)", "offline": reason.isOffline,
        ])
        reconnectActiveSession(id, source: .pathChange)
    }

    func disconnectActiveSession(_ id: SavedWorkspace.ID) {
        // Fallback selection follows the order users see in the switcher
        // and library, not internal activation order.
        let displayedIndex = VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
            .firstIndex { $0.id == id }
        closePreparedTransport(for: id)
        stopTerminalRuntimes(workspaceID: id)
        updateActiveSessions { VoiceMuxActiveSessionCollection.removeWorkspace(id, from: &$0) }
        thawLastScreen(id, reason: "session_closed")
        reconnectCarryovers.removeValue(forKey: id)

        guard case .terminal(let selectedID) = state, selectedID == id else {
            return
        }

        let remaining = VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
        if let displayedIndex, !remaining.isEmpty {
            setState(.terminal(remaining[min(displayedIndex, remaining.count - 1)].id))
            return
        }

        setState(.library)
        scheduleLibrarySSHPrewarm(snapshot: library)
    }

    func automaticReconnectSource(
        for update: TerminalRuntimeStateUpdate
    ) -> TerminalReconnectSource? {
        guard connectionSetup == nil,
              case .terminal(let selectedID) = state,
              selectedID == update.workspaceID else {
            return nil
        }
        guard let reason = update.state.disconnectedReason else { return nil }

        switch update.source {
        case .foreground:
            return reason.allowsForegroundReconnect ? .foreground : nil
        case .runtime:
            let own: TerminalReconnectSource? = reason.allowsAutomaticReconnect
                ? .afterRuntimeDisconnect(reason)
                : nil
            let session = VoiceMuxActiveSessionCollection.session(update.workspaceID, in: activeSessions)
            func hasTriesLeft(_ source: TerminalReconnectSource) -> Bool {
                session?.hasAutomaticReconnectTriesLeft(source) ?? true
            }
            if let own, hasTriesLeft(own) { return own }
            // A retry that was still connecting when the app came back, failing now: the foreground retry it
            // missed.
            if currentAppLifecyclePhase == .active,
               foregroundReconnectOwed.contains(update.workspaceID),
               reason.allowsForegroundReconnect,
               hasTriesLeft(.foreground) {
                return .foreground
            }
            return own
        case .readiness:
            return nil
        }
    }

    func sessionOpenFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.open.\(workspaceID.uuidString)"
    }

    private func sessionShowFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.show.\(workspaceID.uuidString)"
    }

    func sessionReconnectFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.reconnect.\(workspaceID.uuidString)"
    }
}
