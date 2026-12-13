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

    @Environment(\.openURL) private var openURL
    @State private var isReviewingHostKey = false
    @State private var showsAllWorkspaces = false

    /// Why the server couldn't be checked, with what fixes it first: new credentials when they were turned down,
    /// another try otherwise, and Edit Server when nothing answered at its address.
    private func checkFailedNotice(_ failure: ServerCheckFailure) -> some View {
        var actions = [
            failure.opensEditServer
                ? VoiceMuxNotice.Action(
                    title: ErrorCopy.updateCredentials, identifier: "library.server.update-credentials"
                ) { onEditServer(server.id) }
                : VoiceMuxNotice.Action(title: ErrorCopy.tryAgain, identifier: "library.server.retry") {
                    Task { await onRefreshSessions(server.id) }
                }
        ]
        // A refused Local Network permission looks like nothing answering: for a server on it, the second action
        // is the way to allow it (a notice has two; Edit stays in the bar).
        let isLocal = failure == .unreachable && LocalNetworkHost.contains(server.host)
        if isLocal, let settings = URL(string: UIApplication.openSettingsURLString) {
            actions.append(.init(title: "Open Settings", identifier: "library.server.check-failed.settings") {
                openURL(settings)
            })
        } else if failure == .unreachable {
            actions.append(.init(title: "Edit Server", identifier: "library.server.check-failed.edit") {
                onEditServer(server.id)
            })
        }
        return VoiceMuxNotice(
            severity: failure.severity, systemImage: failure.systemImage, title: failure.noticeTitle,
            line: isLocal ? "\(failure.noticeLine) \(ErrorCopy.localNetworkHint)" : failure.noticeLine,
            actions: actions, identifier: "library.server.check-failed"
        )
        .noticeListRow()
    }

    var body: some View {
        List {
            if let challenge = notices.hostKey {
                Section {
                    hostKeyNotice(challenge)
                }
            }

            Section(voiceMuxHeader: "Sessions") {
                if notices.isNeitherBackendInstalled {
                    VoiceMuxNotice(
                        ErrorCopy.backend(.notFound, .tmux), severity: .error, systemImage: "terminal",
                        actions: [
                            .init(title: ErrorCopy.setPath, identifier: "library.server.set-paths") {
                                onEditServer(server.id)
                            },
                            .init(title: ErrorCopy.tryAgain, identifier: "library.server.no-backend.retry") {
                                Task { await onRefreshSessions(server.id) }
                            }
                        ],
                        identifier: "library.server.no-backend"
                    )
                    .noticeListRow()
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
                    checkFailedNotice(failure)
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
                // Voice Control answers to what the button shows, as well as to its spoken name.
                .accessibilityInputLabels(["Edit", "Edit Server"])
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
            discovery.hostKeyChallenge.map { ErrorCopy.HostKey($0).title } ?? "",
            isPresented: $isReviewingHostKey,
            presenting: discovery.hostKeyChallenge
        ) { challenge in
            Button("Cancel", role: .cancel) {}
            if let trust = ErrorCopy.HostKey(challenge).trust {
                Button(trust) {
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
    /// time is routine, a warning; only a changed key, which can mean someone is in the middle, is an error.
    private func hostKeyNotice(_ challenge: SSHHostKeyTrustChallenge) -> some View {
        let isChanged = challenge.kind == .changed
        return VoiceMuxNotice(
            severity: isChanged ? .error : .warning,
            systemImage: isChanged ? "exclamationmark.triangle.fill" : "checkmark.shield",
            title: ErrorCopy.HostKey(challenge).title,
            line: ErrorCopy.HostKey.reviewLine,
            actions: [.init(title: "Review Key", identifier: "library.server.host-key.review") {
                isReviewingHostKey = true
            }],
            identifier: "library.server.host-key"
        )
        .noticeListRow(standsAlone: true)
    }
}

func sshHostKeyTrustMessage(for challenge: SSHHostKeyTrustChallenge) -> String {
    let message = ErrorCopy.HostKey(challenge).message
    return challenge.receivedKeyFingerprintLines.map { "\(message)\n\n\($0)" } ?? message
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

            RowChevron()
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
