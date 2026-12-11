import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What deleting a server removes, worded for the confirmation that comes before it. Mirrors
/// `VoiceMuxRootModel.deleteServer`: the server's saved sessions always go; its sign-in goes only when no
/// other server shares it. VoiceMux only ever detaches from sessions, so they keep running on the server.
struct ServerDeletionConfirmation: Equatable {
    let title: String
    let message: String

    init(server: SavedServer, snapshot: ConnectionLibrarySnapshot) {
        title = "Delete \u{201C}\(server.displayName)\u{201D}?"

        var sentences: [String] = []
        let sessionCount = snapshot.workspaces.filter { $0.serverID == server.id }.count
        switch sessionCount {
        case 0:
            break
        case 1:
            sentences.append("Its saved session is removed from VoiceMux.")
        default:
            sentences.append("Its \(sessionCount) saved sessions are removed from VoiceMux.")
        }

        let sharesSignIn = snapshot.servers.contains {
            $0.id != server.id && $0.identityID == server.identityID
        }
        if !sharesSignIn {
            switch snapshot.identity(id: server.identityID)?.authenticationKind {
            case .privateKey:
                sentences.append(
                    "Its private key is deleted from this device. If VoiceMux generated it, there is no other copy."
                )
            case .password:
                sentences.append("Its saved password is deleted.")
            case .some(.none), nil:
                break
            }
        }

        sentences.append("Sessions on the server keep running.")
        message = sentences.joined(separator: " ")
    }
}

struct ConnectionLibraryView: View {
    private static let collapsedConnectedSessionCount = 3
    private static let collapsedRecentSessionCount = 5

    let snapshot: ConnectionLibrarySnapshot
    let activeSessions: [ActiveTerminalSession]
    let discoveries: [SavedServer.ID: ServerSessionDiscovery]
    /// The settings the library shows (`libraryTerminalSettings`), which the terminal renderer warms up with.
    let terminalSettings: TerminalSettings
    /// What Settings shows and edits: in the library, this iPhone's settings and the defaults.
    let settingsModel: VoiceMuxRootModel
    let shortcutStore: ShortcutStore
    @Binding var presentedServerID: SavedServer.ID?
    let onAddServer: () -> Void
    let onAddWorkspace: (SavedServer.ID, Bool) -> Void
    let onEditServer: (SavedServer.ID) -> Void
    let onEditWorkspace: (SavedServer.ID, SavedWorkspace.ID) -> Void
    let onConnect: (SavedWorkspace.ID) -> Void
    let onConnectAvailableSession: (SavedServer.ID, SessionLocator) -> Void
    let onRefreshServerSessions: (SavedServer.ID) async -> Void
    let onTrustDiscoveryHostKey: (SSHHostKeyTrustChallenge) -> Void
    let onShowActiveSession: (SavedWorkspace.ID) -> Void
    let onDisconnectActiveSession: (SavedWorkspace.ID) -> Void
    let onDeleteServer: (SavedServer.ID) -> Void
    let onDeleteWorkspace: (SavedWorkspace.ID) -> Void

    @State private var showsAllConnectedSessions = false
    @State private var showsAllRecentSessions = false
    @State private var serverPendingDeletion: SavedServer?

    var body: some View {
        let sessionProjection = SessionSwitcherProjection(
            snapshot: snapshot,
            activeSessions: activeSessions,
            discoveries: discoveries,
            selectedSessionID: nil
        )

        Group {
            if snapshot.servers.isEmpty {
                LibraryEmptyState(onAddServer: onAddServer)
            } else {
                List {
                    // A line under each item, none above a section.
                    Group {
                        activeSessionsSection
                        recentSessionsSection
                        serversSection(sessionProjection: sessionProjection)
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                }
                // Inset grouped sections, on a shade of the terminal background (`homeListRowSurface`).
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("library.list")
            }
        }
        .alert(
            serverPendingDeletion.map { ServerDeletionConfirmation(server: $0, snapshot: snapshot).title } ?? "",
            isPresented: Binding(
                get: { serverPendingDeletion != nil },
                set: { if !$0 { serverPendingDeletion = nil } }
            ),
            presenting: serverPendingDeletion
        ) { server in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                onDeleteServer(server.id)
            }
        } message: { server in
            Text(ServerDeletionConfirmation(server: server, snapshot: snapshot).message)
        }
        .libraryHomeGroupedScrollBackground()
        .task(id: terminalRendererWarmupID) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            GhosttyKitRuntime.prewarmTerminalRenderer(terminalSettings: terminalSettings.drawnInTerminal)
        }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    TerminalSettingsView(
                        model: settingsModel,
                        shortcutStore: shortcutStore
                    )
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("library.settings")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: onAddServer) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Server")
                .accessibilityIdentifier("library.add-server")
            }
        }
        .navigationDestination(isPresented: presentedServerIsActive) {
            if let presentedServerID,
               let server = snapshot.server(id: presentedServerID) {
                serverDetail(
                    for: server,
                    availableSessions: sessionProjection.availableSessions(on: server.id)
                )
            }
        }
    }

    private var presentedServerIsActive: Binding<Bool> {
        Binding(
            get: { presentedServerID != nil },
            set: { isActive in
                if !isActive {
                    presentedServerID = nil
                }
            }
        )
    }

    private var terminalRendererWarmupID: String {
        [
            terminalSettings.theme.rawValue,
            terminalSettings.fontSize.map(String.init(describing:)) ?? "default",
        ].joined(separator: ":")
    }

    @ViewBuilder
    private var activeSessionsSection: some View {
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
    private var recentSessionsSection: some View {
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

    private func serversSection(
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
                        latestWorkspace: latest
                    )
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("library.server.row")
                .contextMenu {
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

    private func visibleWorkspaces(for serverID: SavedServer.ID) -> [SavedWorkspace] {
        snapshot.workspaces(for: serverID).filter { workspace in
            activeWorkspaceIDs.contains(workspace.id)
                || SessionReconciliation.includesSavedWorkspace(
                    workspace,
                    discoveries: discoveries
                )
        }
    }

    private func serverDetail(
        for server: SavedServer,
        availableSessions: [AvailableSessionSwitcherItem]
    ) -> some View {
        ServerDetailView(
            server: server,
            workspaces: visibleWorkspaces(for: server.id),
            activeSessions: activeSessions.filter { $0.target.server.id == server.id },
            discovery: discoveries[server.id] ?? .idle,
            notices: (discoveries[server.id] ?? .idle).notices,
            availableSessions: availableSessions,
            onAddWorkspace: { serverID in
                beginNewWorkspace(
                    for: serverID,
                    showsServerSummary: false
                )
            },
            onEditServer: onEditServer,
            onEditWorkspace: onEditWorkspace,
            onConnect: onConnect,
            onConnectAvailableSession: onConnectAvailableSession,
            onRefreshSessions: onRefreshServerSessions,
            onTrustHostKey: onTrustDiscoveryHostKey,
            onDeleteWorkspace: onDeleteWorkspace
        )
    }

    private func beginNewWorkspace(
        for serverID: SavedServer.ID,
        showsServerSummary: Bool
    ) {
        onAddWorkspace(serverID, showsServerSummary)
    }

    private func disconnectActiveSession(_ sessionID: SavedWorkspace.ID) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true

        withTransaction(transaction) {
            onDisconnectActiveSession(sessionID)
        }
    }
}

extension View {
    /// The forms' rows sit on Home's section surface, the server forms and the session form alike.
    func connectionSetupListRowSurface() -> some View {
        homeListRowSurface()
    }

    @ViewBuilder
    func connectionSetupChrome(usesLibraryChrome: Bool) -> some View {
        if usesLibraryChrome {
            voicemuxAppGroupedScrollBackground()
        } else {
            scrollContentBackground(.hidden)
        }
    }
}
