import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension VoiceMuxWorkspaceShell {
    /// Whether Home is on screen, as `routeLayer` shows it.
    var isHomeShown: Bool {
        switch model.state {
        case .library: true
        case .terminal(let id): !model.activeSessions.contains { $0.id == id }
        case .loading, .failed: false
        }
    }

    @ViewBuilder
    var routeLayer: some View {
        routeContent.logsScreen(screenName)
    }

    /// The screen on show, for the log: Home, a server's page over it, a terminal, or neither yet.
    private var screenName: String {
        switch model.state {
        case .loading: "loading"
        case .failed: "failed"
        case .library, .terminal:
            if !isHomeShown { "terminal" } else if presentedServerID != nil { "server" } else { "home" }
        }
    }

    @ViewBuilder
    private var routeContent: some View {
        switch model.state {
        case .library:
            libraryStack

        case .terminal(let id):
            if !model.activeSessions.contains(where: { $0.id == id }) {
                libraryStack
            }

        case .loading, .failed:
            EmptyView()
        }
    }

    private var libraryStack: some View {
        NavigationStack {
            ConnectionLibraryView(
                snapshot: model.library,
                activeSessions: model.activeSessions,
                discoveries: model.sessionDiscoveries,
                terminalSettings: model.libraryTerminalSettings,
                settingsModel: model,
                shortcutStore: shortcutStore,
                presentedServerID: $presentedServerID,
                onAddServer: { model.beginNewServer() },
                onAddWorkspace: { serverID, showsServerSummary in
                    connectionSetupSheetShowsServerSummary = showsServerSummary
                    _ = model.beginNewWorkspace(for: serverID)
                },
                onEditServer: { serverID in
                    Task { await model.beginEditServer(serverID: serverID) }
                },
                onEditWorkspace: { serverID, workspaceID in
                    Task { await model.beginEditWorkspace(serverID: serverID, workspaceID: workspaceID) }
                },
                onConnect: { workspaceID in
                    traceSessionOpenTap(workspaceID)
                    Task { await model.connect(to: workspaceID) }
                },
                onConnectAvailableSession: { serverID, locator in
                    Task {
                        await model.connectToDiscoveredSession(locator, on: serverID)
                    }
                },
                onRefreshServerSessions: { serverID in
                    await model.refreshSessionsAndWait(for: serverID)
                },
                onTrustDiscoveryHostKey: model.trustSessionDiscoveryHostKey,
                onShowActiveSession: { workspaceID in
                    GhosttyRuntimeTrace.flowBegin(
                        sessionShowFlowID(workspaceID),
                        event: "ui.tap.activeSession",
                        fields: ["workspaceID": workspaceID.uuidString]
                    )
                    model.showActiveSession(workspaceID)
                },
                onDisconnectActiveSession: model.disconnectActiveSession,
                onDeleteServer: { serverID in
                    Task { await model.deleteServer(serverID) }
                },
                onDeleteWorkspace: { workspaceID in
                    Task { await model.deleteWorkspace(workspaceID) }
                }
            )
            // Home's way to the agent, over the list's foot; the drawer collapses to it here.
            .safeAreaInset(edge: .bottom) {
                if !usesSDKWidget {
                    AgentAskBar(
                        session: model.agent,
                        startVoice: AgentStartVoiceAction(audio: model.agentAudio, docking: agentDrawerDocking)
                    )
                }
            }
        }
        // The row the agent is opening shows it.
        .agentHomeHighlight(from: model.agent, servers: model.library.servers, sessionTiers: agentSessionNameTiers)
        .modifier(VoiceMuxLegacyBarTint())
        .zIndex(2)
    }

    func traceSessionOpenTap(_ workspaceID: SavedWorkspace.ID) {
        var fields = ["workspaceID": workspaceID.uuidString]
        if let workspace = model.library.workspace(id: workspaceID) {
            fields["session"] = workspace.sessionName
            if let server = model.library.server(id: workspace.serverID) {
                fields["server"] = server.displayName
                fields["host"] = server.host
            }
        }

        GhosttyRuntimeTrace.flowBegin(
            sessionOpenFlowID(workspaceID),
            event: "ui.tap.session",
            fields: fields
        )
    }

    private func sessionOpenFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.open.\(workspaceID.uuidString)"
    }

    private func sessionShowFlowID(_ workspaceID: SavedWorkspace.ID) -> String {
        "session.show.\(workspaceID.uuidString)"
    }
}
