import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ServerDetailView: View {
    private static let collapsedWorkspaceCount = 3
    private static let maximumInlineAvailableSessionCount = 3

    let server: SavedServer
    let workspaces: [SavedWorkspace]
    let activeSessions: [ActiveTerminalSession]
    let discovery: ServerSessionDiscovery
    let notices: ServerDiscoveryNotices
    let availableSessions: [AvailableSessionSwitcherItem]
    let onAddWorkspace: (SavedServer.ID) -> Void
    let onEditServer: (SavedServer.ID) -> Void
    let onEditWorkspace: (SavedServer.ID, SavedWorkspace.ID) -> Void
    let onConnect: (SavedWorkspace.ID) -> Void
    let onConnectAvailableSession: (SavedServer.ID, SessionLocator) -> Void
    let onRefreshSessions: (SavedServer.ID) async -> Void
    let onTrustHostKey: (SSHHostKeyTrustChallenge) -> Void
    let onDeleteWorkspace: (SavedWorkspace.ID) -> Void

    @State private var isReviewingHostKey = false
    @State private var showsAllWorkspaces = false

    /// Why the server couldn't be checked, in a line, with what fixes it: new credentials when they were turned
    /// down, another try otherwise.
    @ViewBuilder
    private func checkFailedRow(_ failure: ServerCheckFailure) -> some View {
        switch failure {
        case .authentication:
            ServerStateRow(
                systemImage: "lock.trianglebadge.exclamationmark",
                message: "The server turned down the saved credentials.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Update Credentials",
                actionIdentifier: "library.server.update-credentials"
            ) {
                onEditServer(server.id)
            }
        case .offline:
            ServerStateRow(
                systemImage: "wifi.slash",
                message: "No network, so this server can't be checked.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        case .unreachable:
            ServerStateRow(
                systemImage: "network.slash",
                message: "Couldn't reach the server. Check the address, port, network, or VPN.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        case .other:
            ServerStateRow(
                systemImage: "exclamationmark.triangle",
                message: "Couldn't check this server, so its other sessions aren't listed.",
                messageIdentifier: "library.server.check-failed",
                actionTitle: "Try Again",
                actionIdentifier: "library.server.retry"
            ) { Task { await onRefreshSessions(server.id) } }
        }
    }

    var body: some View {
        List {
            if let challenge = notices.hostKey {
                Section {
                    hostKeyRow(challenge)
                }
                .homeListRowSurface()
            }

            Section(voiceMuxHeader: "Sessions") {
                if notices.isNeitherBackendInstalled {
                    ServerStateRow(
                        systemImage: "terminal",
                        message: "VoiceMux couldn't find tmux on this server.",
                        messageIdentifier: "library.server.no-backend",
                        actionTitle: "Set Paths",
                        actionIdentifier: "library.server.set-paths"
                    ) {
                        onEditServer(server.id)
                    }
                } else if workspaces.isEmpty && availableSessions.isEmpty && discovery.tmux.phase == .loaded {
                    ServerStateRow(
                        systemImage: "tray",
                        message: "No sessions on this server yet.",
                        messageIdentifier: "library.server.no-sessions",
                        actionTitle: "New Session",
                        actionIdentifier: "library.server.new-session.empty"
                    ) {
                        onAddWorkspace(server.id)
                    }
                }

                ForEach(visibleWorkspaces) { workspace in
                    let problem = notices.backendProblems[workspace.backend]
                    Button {
                        if problem?.isFixedByPath == true {
                            onEditServer(server.id)
                        } else {
                            onConnect(workspace.id)
                        }
                    } label: {
                        SessionLibraryRow(
                            server: server,
                            workspace: workspace,
                            runtimeState: activeSession(for: workspace.id)?.runtimeState,
                            subtitleMode: .lastOpenedOnly,
                            problem: problem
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
                }

                if workspaces.count > Self.collapsedWorkspaceCount {
                    Button {
                        withAnimation(.snappy) {
                            showsAllWorkspaces.toggle()
                        }
                    } label: {
                        DisclosureRowLabel(
                            title: showsAllWorkspaces ? "Show fewer" : "Show more",
                            systemImage: showsAllWorkspaces ? "chevron.up" : "chevron.down"
                        )
                    }
                    .accessibilityIdentifier("library.server.sessions.toggle")
                }

                ForEach(inlineAvailableSessions) { session in
                    Button {
                        onConnectAvailableSession(server.id, session.id.locator)
                    } label: {
                        AvailableServerSessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library.server.available.session")
                }

                if discovery.isLoading || discovery.isIdle {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Checking the server…")
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .accessibilityIdentifier("library.server.available.loading")
                } else if let failure = notices.checkFailure {
                    checkFailedRow(failure)
                }

                if availableSessions.count > Self.maximumInlineAvailableSessionCount {
                    NavigationLink {
                        ServerAvailableSessionsView(
                            sessions: availableSessions,
                            onSelect: { locator in
                                onConnectAvailableSession(server.id, locator)
                            }
                        )
                    } label: {
                        Text("Show All")
                    }
                    .accessibilityIdentifier("library.server.available.view-all")
                }
            }
            .homeListRowSurface()
        }
        .listStyle(.insetGrouped)
        .libraryHomeGroupedScrollBackground()
        .refreshable {
            await onRefreshSessions(server.id)
        }
        .task(id: server.id) {
            guard discovery.hasIdleBackend else { return }
            await onRefreshSessions(server.id)
        }
        .navigationTitle(server.displayName, withSubtitle: server.displayAddress)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("library.server.detail")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onEditServer(server.id)
                } label: {
                    Text("Edit")
                }
                .accessibilityLabel("Edit Server")
                .accessibilityIdentifier("library.server.edit")
            }
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onAddWorkspace(server.id)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Session")
                .accessibilityIdentifier("library.server.new-session.toolbar")
            }
        }
        .alert(
            "Trust This Server?",
            isPresented: $isReviewingHostKey,
            presenting: discovery.hostKeyChallenge
        ) { challenge in
            Button("Cancel", role: .cancel) {}
            if challenge.receivedKeyFingerprint != nil {
                Button(challenge.kind == .changed ? "Update Trust" : "Trust Server") {
                    onTrustHostKey(challenge)
                }
            }
        } message: { challenge in
            Text(sshHostKeyTrustMessage(for: challenge))
        }
    }

    private var activeWorkspaceIDs: Set<SavedWorkspace.ID> {
        Set(activeSessions.map(\.id))
    }

    private func activeSession(for workspaceID: SavedWorkspace.ID) -> ActiveTerminalSession? {
        activeSessions.first { $0.id == workspaceID }
    }

    private var visibleWorkspaces: [SavedWorkspace] {
        guard !showsAllWorkspaces else { return workspaces }
        return Array(workspaces.prefix(Self.collapsedWorkspaceCount))
    }

    private var inlineAvailableSessions: [AvailableSessionSwitcherItem] {
        Array(availableSessions.prefix(Self.maximumInlineAvailableSessionCount))
    }

    /// At the top: nothing on the server can be checked until the key is reviewed. A key seen for the first
    /// time is routine; only a changed key, which can mean someone is in the middle, is red.
    private func hostKeyRow(_ challenge: SSHHostKeyTrustChallenge) -> some View {
        let isChanged = challenge.kind == .changed
        return Button {
            isReviewingHostKey = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isChanged ? "exclamationmark.triangle.fill" : "checkmark.shield")
                    .font(VoiceMuxFont.title3)
                    .foregroundStyle(isChanged ? Color.red : Color.secondary)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isChanged ? "Host key changed" : "Verify this server")
                        .font(VoiceMuxFont.headline)
                        .foregroundStyle(isChanged ? Color.red : VoiceMuxAccent.fill)
                    Text(isChanged ? "VoiceMux won't connect until you review it." : "First connection. Check its host key.")
                        .font(VoiceMuxFont.subheadline)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }

                Spacer(minLength: 8)

                LibraryRowChevron()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.server.host-key")
    }
}

func sshHostKeyTrustMessage(for challenge: SSHHostKeyTrustChallenge) -> String {
    guard let fingerprint = challenge.receivedKeyFingerprintLines else {
        return "VoiceMux couldn’t verify the SSH host key for \(challenge.displayHost), so trust is unavailable."
    }
    if challenge.kind == .changed {
        return "The SSH host key for \(challenge.displayHost) changed. Update trust only if this fingerprint is correct:\n\n\(fingerprint)"
    }
    return "Trust only if this fingerprint matches \(challenge.displayHost):\n\n\(fingerprint)"
}

private struct AvailableServerSessionRow: View {
    let session: AvailableSessionSwitcherItem

    private var sessionName: String {
        session.id.locator.name
    }

    private var detail: String {
        return session.isRunning ? "On the server" : "Stopped"
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: session.id.locator.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(sessionName)
                    .font(VoiceMuxFont.headline)
                    .voicemuxRowLineLimit()
                    .truncationMode(.middle)
                Text(detail)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(sessionName), \(session.id.locator.backend.displayName), \(detail)")
        .accessibilityHint("Add this session to VoiceMux")
        .accessibilityAddTraits(.isButton)
    }
}

private struct ServerAvailableSessionsView: View {
    let sessions: [AvailableSessionSwitcherItem]
    let onSelect: (SessionLocator) -> Void

    @State private var query = ""

    var body: some View {
        List {
            Section {
                ForEach(filteredSessions) { session in
                    Button {
                        onSelect(session.id.locator)
                    } label: {
                        AvailableServerSessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library.server.available.result")
                }

                if filteredSessions.isEmpty {
                    VoiceMuxUnavailableView.search(text: query)
                        .listRowSeparator(.hidden)
                }
            }
            .homeListRowSurface()
        }
        .listStyle(.insetGrouped)
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Available Sessions")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search sessions")
    }

    private var filteredSessions: [AvailableSessionSwitcherItem] {
        guard !query.isEmpty else { return sessions }
        return sessions.filter {
            $0.id.locator.name.localizedCaseInsensitiveContains(query)
        }
    }
}
