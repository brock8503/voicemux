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
    static let collapsedConnectedSessionCount = 3
    static let collapsedRecentSessionCount = 5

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

    @State var showsAllConnectedSessions = false
    @State var showsAllRecentSessions = false
    @State var serverPendingDeletion: SavedServer?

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
                        serversSection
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
                NavigationLink(value: HomeRoute.settings) {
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
                .keyboardShortcut("n", modifiers: .command)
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
        // Built when pushed, not with every row and the toolbar on each Home build: a page built inline reads the
        // root model as Home's body runs, so Home ran again whenever what Settings reads changed.
        .navigationDestination(for: HomeRoute.self) { route in
            switch route {
            case .server(let serverID):
                if let server = snapshot.server(id: serverID) {
                    serverDetail(
                        for: server,
                        availableSessions: sessionProjection.availableSessions(on: server.id)
                    )
                }
            case .settings:
                TerminalSettingsView(
                    model: settingsModel,
                    shortcutStore: shortcutStore
                )
            }
        }
    }

    /// Where Home's server rows and Settings button go.
    enum HomeRoute: Hashable {
        case server(SavedServer.ID)
        case settings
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

    func serverDetail(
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

    func beginNewWorkspace(
        for serverID: SavedServer.ID,
        showsServerSummary: Bool
    ) {
        onAddWorkspace(serverID, showsServerSummary)
    }

    func disconnectActiveSession(_ sessionID: SavedWorkspace.ID) {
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
