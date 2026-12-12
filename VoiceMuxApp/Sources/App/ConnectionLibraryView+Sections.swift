import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ConnectionLibraryView {
    @ViewBuilder
    var activeSessionsSection: some View {
        if !sortedActiveSessions.isEmpty {
            Section {
                ForEach(visibleConnectedSessions) { session in
                    Button {
                        onShowActiveSession(session.id)
                    } label: {
                        ActiveSessionLibraryRow(session: session)
                            .accessibilityIdentifier("library.active-session.show")
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        HomeSwipeButton("Disconnect", systemImage: "xmark") {
                            disconnectActiveSession(session.id)
                        }
                    }
                    .homeListRowSurface(opening: session.target.server.id, session: session.target.workspace.sessionName)
                }

                if sortedActiveSessions.count > Self.collapsedConnectedSessionCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllConnectedSessions.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllConnectedSessions ? "Show fewer" : "View all \(sortedActiveSessions.count)",
                            systemImage: showsAllConnectedSessions ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.connected-sessions.toggle")
                    .homeListRowSurface()
                }
            } header: {
                VoiceMuxSectionHeader("Active Sessions")
            }
        }
    }

    @ViewBuilder
    var recentSessionsSection: some View {
        if !recentWorkspaces.isEmpty {
            Section {
                ForEach(visibleRecentWorkspaces) { workspace in
                    if let server = snapshot.server(id: workspace.serverID) {
                        Button {
                            onConnect(workspace.id)
                        } label: {
                            SessionLibraryRow(
                                server: server,
                                workspace: workspace,
                                runtimeState: nil,
                                subtitleMode: .serverAndLastOpened
                            )
                            .accessibilityIdentifier("library.session.resume")
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            HomeSwipeButton("Edit", systemImage: "pencil") {
                                onEditWorkspace(server.id, workspace.id)
                            }

                            HomeSwipeButton("Delete", systemImage: "trash", role: .destructive) {
                                onDeleteWorkspace(workspace.id)
                            }
                        }
                        .homeListRowSurface(opening: server.id, session: workspace.sessionName)
                    }
                }

                if recentWorkspaces.count > Self.collapsedRecentSessionCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllRecentSessions.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllRecentSessions ? "Show fewer" : "View all \(recentWorkspaces.count)",
                            systemImage: showsAllRecentSessions ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.recent-sessions.toggle")
                    .homeListRowSurface()
                }
            } header: {
                VoiceMuxSectionHeader("Recent Sessions")
            }
        }
    }

    func serversSection(
        sessionProjection: SessionSwitcherProjection
    ) -> some View {
        Section {
            ForEach(snapshot.servers) { server in
                let workspaces = visibleWorkspaces(for: server.id)
                let latest = workspaces.first

                NavigationLink {
                    serverDetail(
                        for: server,
                        availableSessions: sessionProjection.availableSessions(on: server.id)
                    )
                } label: {
                    ServerLibraryRow(
                        server: server,
                        sessionCount: SessionReconciliation.awaitsFirstList(on: server.id, discoveries: discoveries)
                            ? nil : workspaces.count,
                        connectedSessionCount: connectedSessionCount(for: server.id),
                        latestWorkspace: latest,
                        status: discoveries[server.id].flatMap(ServerRowStatus.status(for:))
                    )
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("library.server.row")
                .contextMenu { serverContextMenu(for: server, latest: latest) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Asks first (`serverPendingDeletion`'s alert).
                    HomeSwipeButton("Delete", systemImage: "trash", role: .destructive) {
                        serverPendingDeletion = server
                    }

                    if let latest {
                        HomeSwipeButton("Resume", systemImage: "play.fill") {
                            onConnect(latest.id)
                        }
                    }
                }
                .swipeActions(edge: .leading) {
                    HomeSwipeButton("New Session", systemImage: "plus") {
                        beginNewWorkspace(
                            for: server.id,
                            showsServerSummary: true
                        )
                    }
                }
                .homeListRowSurface()
            }
        } header: {
            VoiceMuxSectionHeader("Servers")
        }
    }

    /// A server row's context menu: a new session, the latest to resume, edit, and delete.
    @ViewBuilder
    func serverContextMenu(for server: SavedServer, latest: SavedWorkspace?) -> some View {
        Button {
            beginNewWorkspace(
                for: server.id,
                showsServerSummary: true
            )
        } label: {
            Label("New Session", systemImage: "plus")
        }

        if let latest {
            Button {
                onConnect(latest.id)
            } label: {
                Label("Resume Latest", systemImage: "play.fill")
            }
        }

        Button {
            onEditServer(server.id)
        } label: {
            Label("Edit Server", systemImage: "pencil")
        }

        Button(role: .destructive) {
            serverPendingDeletion = server
        } label: {
            Label("Delete Server", systemImage: "trash")
        }
    }

    private var sortedActiveSessions: [ActiveTerminalSession] {
        VoiceMuxActiveSessionCollection.sortedForDisplay(activeSessions)
    }

    private var visibleConnectedSessions: [ActiveTerminalSession] {
        guard !showsAllConnectedSessions else { return sortedActiveSessions }
        return Array(sortedActiveSessions.prefix(Self.collapsedConnectedSessionCount))
    }

    private var activeWorkspaceIDs: Set<SavedWorkspace.ID> {
        Set(activeSessions.map(\.id))
    }

    private var recentWorkspaces: [SavedWorkspace] {
        snapshot.recentWorkspaces(excluding: activeWorkspaceIDs).filter {
            SessionReconciliation.includesSavedWorkspace(
                $0,
                discoveries: discoveries
            )
        }
    }

    private var visibleRecentWorkspaces: [SavedWorkspace] {
        guard !showsAllRecentSessions else { return recentWorkspaces }
        return Array(recentWorkspaces.prefix(Self.collapsedRecentSessionCount))
    }

    private func connectedSessionCount(for serverID: SavedServer.ID) -> Int {
        activeSessions.filter {
            $0.target.server.id == serverID
                && TerminalRuntimeStateProjection.isRootVisibleConnected($0.runtimeState)
        }.count
    }

    func visibleWorkspaces(for serverID: SavedServer.ID) -> [SavedWorkspace] {
        snapshot.workspaces(for: serverID).filter { workspace in
            activeWorkspaceIDs.contains(workspace.id)
                || SessionReconciliation.includesSavedWorkspace(
                    workspace,
                    discoveries: discoveries
                )
        }
    }
}
