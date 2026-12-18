import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension VoiceMuxWorkspaceShell {
    /// The servers and sessions the terminal's navigation menu lists.
    var navigationContext: TerminalNavigationContext {
        let currentServerID = selectedActiveSession?.target.server.id
        var context = TerminalNavigationContext(
            servers: TerminalNavigationProjection.servers(model.library.servers, currentServerID: currentServerID),
            currentServerID: currentServerID,
            sessions: { serverID in
                TerminalNavigationProjection.sessions(
                    on: serverID,
                    snapshot: model.library,
                    activeSessions: model.activeSessions,
                    discoveries: model.sessionDiscoveries,
                    selectedSessionID: selectedTerminalID
                )
            },
            refreshSessions: { model.refreshSessions(for: $0) },
            openSession: openNavigationSession,
            sessionRenamed: { route, name in
                // Only the session on screen can be renamed, and it is always an open one.
                guard case .active(let id) = route else { return }
                Task { await model.recordRenamedSession(id, to: name) }
            },
            connectServer: connectNavigationServer,
            // These leave the terminal, or present a sheet of their own, so the agent's sheet docks first; choosing
            // a session, window or pane keeps it up over the terminal they switch.
            newSession: { serverID in
                agentDrawerDocking.presentAfterDocking { _ = model.beginNewWorkspace(for: serverID) }
            },
            addServer: { agentDrawerDocking.presentAfterDocking { model.beginNewServer() } },
            openSettings: { agentDrawerDocking.presentAfterDocking { isTerminalSettingsPresented = true } },
            goHome: { agentDrawerDocking.presentAfterDocking { Task { await model.showLibrary() } } }
        )
        if let places = TmuxPlaceRecorder.app { context.history = places.navigationHistory(model: model) }
        #if DEBUG
        let sessionName = selectedActiveSession.flatMap { model.library.workspace(id: $0.id)?.sessionName }
        if let stub = TerminalNavigationHistory.uiTestStub(serverID: currentServerID, sessionName: sessionName) {
            context.history = stub
        }
        #endif
        return context
    }

    private func openNavigationSession(_ route: TerminalNavigationSession.Route) {
        switch route {
        case .active(let id):
            model.showActiveSession(id)
        case .recent(let id):
            traceSessionOpenTap(id)
            Task { await model.connect(to: id) }
        case .available(let identity):
            Task { await model.connectToDiscoveredSession(identity.locator, on: identity.serverID) }
        }
    }

    /// A server's own session to land in: one open on it, else the one opened last, else a new one.
    private func connectNavigationServer(_ serverID: SavedServer.ID) {
        if let active = VoiceMuxActiveSessionCollection.sortedForDisplay(model.activeSessions)
            .first(where: { $0.target.server.id == serverID }) {
            model.showActiveSession(active.id)
        } else if let recent = model.library.workspaces
            .filter({ $0.serverID == serverID })
            .max(by: { $0.lastOpenedAt < $1.lastOpenedAt }) {
            openNavigationSession(.recent(recent.id))
        } else {
            _ = model.beginNewWorkspace(for: serverID)
        }
    }

    /// Opens the session switcher, once the agent drawer (when up) has docked and gone.
    func showSessions() {
        agentDrawerDocking.presentAfterDocking { isSessionSwitcherPresented = true }
    }
}
