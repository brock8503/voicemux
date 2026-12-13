import Combine
import Foundation
import SwiftUI

// Listing each server's sessions: refreshes, their results and their host keys.
extension VoiceMuxRootModel {
    func sessionDiscovery(
        for serverID: SavedServer.ID?
    ) -> ServerSessionDiscovery {
        guard let serverID else { return .idle }
        return sessionDiscoveries[serverID] ?? .idle
    }

    func discoveryNotices(for serverID: SavedServer.ID) -> ServerDiscoveryNotices {
        guard library.server(id: serverID) != nil else { return .none }
        return sessionDiscovery(for: serverID).notices
    }

    func refreshSessions() {
        for server in library.servers {
            refreshSessions(for: server.id)
        }
    }

    /// Coalesces launch and explicit refresh requests for one server. A
    /// completed result must still match the server profile it started with;
    /// editing or deleting that server makes the result stale.
    func refreshSessions(for serverID: SavedServer.ID) {
        guard sessionRefreshes[serverID] == nil,
              let server = library.server(id: serverID) else {
            return
        }

        let refreshID = UUID()
        setSessionDiscovery(sessionDiscovery(for: serverID)
            .mapping { $0.startingRefresh() }, for: serverID)
        let requestedAt = GhosttyRuntimeTrace.nowNanos()
        // Home's lists are what the user waits for: at utility priority, dictation's model warming up as the app
        // became active held a launch's refreshes back by 700 ms on a phone in Low Power Mode.
        let task = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            VoiceMuxLog.info(.ssh, "sessions.refreshStarted", [
                "server_id": serverID.uuidString,
                "wait_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt),
            ])
            await self.performSessionRefresh(
                for: server,
                refreshID: refreshID
            )
        }
        sessionRefreshes[serverID] = SessionRefresh(id: refreshID, task: task)
        if sessionDiscovery(for: serverID).tmux.withholdsSavedSessions {
            Task { [weak self] in
                try? await Task.sleep(for: Self.firstSessionListWait)
                guard let self, self.sessionRefreshes[serverID]?.id == refreshID else { return }
                self.setSessionDiscovery(self.sessionDiscovery(for: serverID)
                    .mapping { $0.releasingSavedSessions() }, for: serverID)
            }
        }
    }

    /// How long a server's saved sessions wait for its first list of sessions before showing anyway: a list that
    /// comes by then shows only those tmux still has, and a slower one (a server that doesn't answer, a sign-in
    /// that waits on the user) doesn't keep them from being tried. A list takes about a second over Tailscale, and
    /// about nine round trips (connect, key exchange, sign-in, the command): under three seconds at 300 ms each.
    static let firstSessionListWait: Duration = .seconds(3)

    /// How long tmux's word that the server's sessions changed waits for more of it, so a burst (a script making
    /// several sessions) lists them once.
    static let sessionsChangedSettle: Duration = .milliseconds(300)

    /// tmux said a session on `serverID` was made or killed, by anyone: its sessions are listed again once a burst
    /// has passed, so the menu and Home show the change while they're open.
    func tmuxSessionsChanged(serverID: SavedServer.ID) {
        sessionsChangedRefreshes[serverID]?.cancel()
        sessionsChangedRefreshes[serverID] = Task { [weak self] in
            try? await Task.sleep(for: Self.sessionsChangedSettle)
            guard !Task.isCancelled, let self else { return }
            self.sessionsChangedRefreshes[serverID] = nil
            VoiceMuxLog.debug(.app, "sessions.changedRefresh")
            self.refreshSessions(for: serverID)
        }
    }

    func refreshSessionsAndWait(for serverID: SavedServer.ID) async {
        refreshSessions(for: serverID)
        guard let refresh = sessionRefreshes[serverID] else { return }
        await refresh.task.value
    }

    func trustSessionDiscoveryHostKey(_ challenge: SSHHostKeyTrustChallenge) {
        guard library.server(id: challenge.serverID) != nil,
              sessionDiscovery(for: challenge.serverID).hostKeyChallenge == challenge else {
            return
        }

        do {
            try dependencies.trustedHostStore.trustHostKey(challenge)
            refreshSessions(for: challenge.serverID)
        } catch {
            setSessionDiscovery(sessionDiscovery(
                for: challenge.serverID
            ).mapping { $0.failingRefresh() }, for: challenge.serverID)
        }
    }

    /// The tmux version on a saved server, from where its last discovery found tmux; nil when that isn't known or
    /// `-V` says nothing VoiceMux reads. A failure is logged, never the version or the path.
    func tmuxVersion(for serverID: SavedServer.ID) async -> String? {
        guard let server = library.servers.first(where: { $0.id == serverID }),
              let executable = sessionDiscovery(for: serverID).tmux.executablePath
        else { return nil }
        do {
            let sshAuth = try await resolveSSHAuth(for: server)
            let versionTarget = target(
                server: server, workspace: SavedWorkspace(serverID: server.id, sessionName: ""), sshAuth: sshAuth
            )
            return try await dependencies.readTmuxVersion(for: versionTarget, executable: executable)
        } catch {
            VoiceMuxLog.warning(.ssh, "tmuxVersion.failed", [:], error: error)
            return nil
        }
    }

    /// Lists both backends' sessions over the server's SSH connection, each applied as it arrives, so a
    /// slow or missing backend doesn't hold back the other.
    private func performSessionRefresh(
        for server: SavedServer,
        refreshID: UUID
    ) async {
        defer { finishSessionRefresh(for: server.id, refreshID: refreshID) }

        let sshAuth: ResolvedSSHAuth
        do {
            sshAuth = try await resolveSSHAuth(for: server)
        } catch {
            guard isCurrentSessionRefresh(server, refreshID: refreshID) else { return }
            let isNetworkUsable = networkPathObserver.isUsable
            setSessionDiscovery(sessionDiscovery(for: server.id).mapping {
                Self.applying(.failure(error), to: $0, backend: nil, configuredPath: nil, isNetworkUsable: isNetworkUsable)
            }, for: server.id)
            return
        }
        guard isCurrentSessionRefresh(server, refreshID: refreshID) else { return }
        let discoveryTarget = target(
            server: server,
            workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
            sshAuth: sshAuth
        )
        let dependencies = dependencies
        // Each child awaits before building its tuple: optimized Swift 6.3 and 6.4 builds return the wrong first
        // element from a tuple expression that contains the `await`.
        await withTaskGroup(of: (SessionBackend, Result<SessionListing, Error>).self) { group in
            var running = 0
            group.addTask {
                do {
                    let listing = try await dependencies.discoverTmuxSessions(for: discoveryTarget)
                    return (.tmux, .success(listing))
                } catch {
                    return (.tmux, .failure(error))
                }
            }
            running += 1
            for await (backend, result) in group {
                running -= 1
                guard isCurrentSessionRefresh(server, refreshID: refreshID) else { continue }
                let discovery = discoveryApplying(result, backend: backend, server: server)
                // With the last result shown the refresh is done: a refresh asked for from it, as the trust its
                // host-key challenge asks for, runs rather than finding this one still going.
                if running == 0 { finishSessionRefresh(for: server.id, refreshID: refreshID) }
                setSessionDiscovery(discovery, for: server.id)
            }
        }
    }

    /// The server's discovery with one backend's listing, or its failure, applied; a failure to list is logged.
    private func discoveryApplying(
        _ result: Result<SessionListing, Error>,
        backend: SessionBackend,
        server: SavedServer
    ) -> ServerSessionDiscovery {
        if case .failure(let error) = result, Self.isDiscoveryFailure(error) {
            VoiceMuxLog.error(.ssh, "discovery.failed", [
                "server_id": server.id.uuidString, "backend": backend.rawValue,
                "cause": error is RemoteProgramFailure
                    ? "program"
                    : "\(ServerCheckFailure(error).markingOffline(isNetworkUsable: networkPathObserver.isUsable))",
            ], error: error)
        }
        var discovery = sessionDiscovery(for: server.id)
        discovery[backend] = Self.applying(
            result,
            to: discovery[backend],
            backend: backend,
            configuredPath: server.executablePath(for: backend),
            isNetworkUsable: networkPathObserver.isUsable
        )
        return discovery
    }

    /// Discovery is auxiliary: a failure stays in the server's discovery state and never replaces the app
    /// route. `backend` is nil for a failure before either backend ran; `configuredPath` is the backend's
    /// path set in Edit Server, nil for Automatic.
    private static func applying(
        _ result: Result<SessionListing, Error>,
        to state: SessionDiscoveryState,
        backend: SessionBackend?,
        configuredPath: String?,
        isNetworkUsable: Bool
    ) -> SessionDiscoveryState {
        switch result {
        case .success(let listing):
            return state.finishingRefresh(with: SessionListing(
                executablePath: listing.executablePath,
                sessions: normalizedSessions(listing.sessions)
            ))
        case .failure(let error) where error is CancellationError:
            return state.cancellingRefresh()
        case .failure(SecureEnclaveSSHError.unavailableWhileLocked):
            // The key waits for the device to be unlocked: the check didn't run, as one cancelled didn't.
            return state.cancellingRefresh()
        case .failure(TrustedHostStoreError.hostKeyTrustRequired(let challenge)):
            return state.failingRefresh(hostKeyChallenge: challenge)
        case .failure(let error):
            return state.failingRefresh(
                problem: backend == nil ? nil : BackendProblem(discoveryError: error, path: configuredPath),
                failure: ServerCheckFailure(error).markingOffline(isNetworkUsable: isNetworkUsable)
            )
        }
    }

    /// A cancelled check, a locked device's key and a host key to review stop a discovery without failing it.
    private static func isDiscoveryFailure(_ error: any Error) -> Bool {
        if error is CancellationError || error is TrustedHostStoreError { return false }
        if case .unavailableWhileLocked? = error as? SecureEnclaveSSHError { return false }
        return true
    }

    private static func normalizedSessions(_ sessions: [DiscoveredSession]) -> [DiscoveredSession] {
        var seen = Set<String>()
        return sessions.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
    }

    private func isCurrentSessionRefresh(
        _ server: SavedServer,
        refreshID: UUID
    ) -> Bool {
        sessionRefreshes[server.id]?.id == refreshID
            && library.server(id: server.id) == server
    }

    private func finishSessionRefresh(
        for serverID: SavedServer.ID,
        refreshID: UUID
    ) {
        guard sessionRefreshes[serverID]?.id == refreshID else { return }
        sessionRefreshes.removeValue(forKey: serverID)
    }

    func invalidateSessionRefresh(for serverID: SavedServer.ID) {
        sessionRefreshes.removeValue(forKey: serverID)?.task.cancel()
        setSessionDiscovery(nil, for: serverID)
    }

    func cancelSessionRefreshForInteractiveConnection(
        serverID: SavedServer.ID
    ) {
        guard let refresh = sessionRefreshes.removeValue(forKey: serverID) else { return }
        refresh.task.cancel()
        setSessionDiscovery(sessionDiscovery(for: serverID)
            .mapping { $0.cancellingRefresh() }, for: serverID)
    }

    func cancelAllSessionRefreshes() {
        let refreshes = sessionRefreshes
        sessionRefreshes.removeAll()
        for (serverID, refresh) in refreshes {
            refresh.task.cancel()
            setSessionDiscovery(sessionDiscovery(for: serverID)
                .mapping { $0.cancellingRefresh() }, for: serverID)
        }
    }
}
