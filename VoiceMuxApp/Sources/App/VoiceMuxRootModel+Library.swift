import Combine
import Foundation
import SwiftUI

// The connection library: loading it, showing it, deleting from it and warming its SSH connections.
extension VoiceMuxRootModel {
    func load() async {
        guard setupAllowsLibraryReload else { return }
        do {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
            try await dependencies.seedDebugConnectionIfRequested()
#endif

            await reloadAgentConfiguration()
            let terminalSettings = try await dependencies.settingsRepository.loadSettings()
            dependencies.applyHostKeyPolicy(allowInsecureRSA: terminalSettings.allowInsecureRSAHostKeys)
            let library = try await dependencies.profileRepository.loadSnapshot()
            // Cached tmux options apply from the start, so the library's prewarmed targets match the sessions.
            for server in library.servers {
                await loadCachedTmuxConfig(for: server)
            }
            guard setupAllowsLibraryReload else { return }
            self.setTerminalSettings(terminalSettings)
            updateLibrary(library)
            // A terminal iOS killed in the background opens straight from the loading screen, never through Home.
            if !holdLaunchForLastTerminal() { setState(.library) }
            scheduleLibrarySSHPrewarm(snapshot: library)
            // Each launch check is registered before load returns, so a later
            // request for the same server joins it instead of repeating it.
            refreshSessions()
        } catch {
            guard setupAllowsLibraryReload else { return }
            transitionToFailed(error)
        }
    }

    func showLibrary() async {
        guard setupAllowsLibraryReload else { return }
        do {
            let terminalSettings = try await dependencies.settingsRepository.loadSettings()
            dependencies.applyHostKeyPolicy(allowInsecureRSA: terminalSettings.allowInsecureRSAHostKeys)
            let library = try await dependencies.profileRepository.loadSnapshot()
            guard setupAllowsLibraryReload else { return }
            self.setTerminalSettings(terminalSettings)
            updateLibrary(library)
            setState(.library)
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            guard setupAllowsLibraryReload else { return }
            transitionToFailed(error)
        }
    }

    private var setupAllowsLibraryReload: Bool {
        activeSetupAction == nil && currentSetupID == nil && connectionSetup == nil
    }

    func updateLibrary(_ snapshot: ConnectionLibrarySnapshot) {
        let previous = library
        setLibrary(snapshot)
        forgetTmuxConfigsNoLongerUsed()
        applyTmuxConfigSwitches(since: previous)
        applyDebugShareSwitches(since: previous)
    }

    func deleteServer(_ id: SavedServer.ID) async {
        do {
            let deletedServer = library.server(id: id)
            invalidateSessionRefresh(for: id)
            try await dependencies.profileRepository.deleteServer(id: id)
            try dependencies.trustedHostStore.deleteIdentity(for: id)
            var snapshot = try await dependencies.profileRepository.loadSnapshot()
            if let identityID = deletedServer?.identityID,
               !snapshot.servers.contains(where: { $0.identityID == identityID }) {
                if let identity = library.identity(id: identityID) ?? snapshot.identity(id: identityID) {
                    try await dependencies.credentialStore.deleteCredential(
                        identityID: identity.id
                    )
                }
                try await dependencies.profileRepository.deleteIdentity(id: identityID)
                snapshot = try await dependencies.profileRepository.loadSnapshot()
            }
            VoiceMuxLog.info(.settings, "server.deleted", [
                "server": deletedServer?.displayName ?? "unknown",
                "live_sessions": activeSessions.filter { $0.target.server.id == id }.count,
            ])
            closePreparedTransports(forServerID: id)
            dependencies.closeIdleSSHConnections(forServerID: id)
            stopTerminalRuntimes(serverID: id)
            updateActiveSessions { VoiceMuxActiveSessionCollection.removeServer(id, from: &$0) }
            updateLibrary(snapshot)
            // After the library drops the server, so no read of its options can cache them again.
            await writeTmuxConfigCache { await $0.delete(serverID: id) }.value
            KittyImageDiskCache.shared.dropServer(id)
            composerDrafts?.dropServer(id)
            setState(.library)
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            VoiceMuxLog.error(.settings, "server.deleteFailed", error: error)
            transitionToFailed(error)
        }
    }

    func deleteWorkspace(_ id: SavedWorkspace.ID) async {
        do {
            VoiceMuxLog.info(.settings, "session.deleted", [
                "session": library.workspace(id: id)?.sessionName ?? "unknown",
            ])
            try await dependencies.profileRepository.deleteWorkspace(id: id)
            closePreparedTransport(for: id)
            stopTerminalRuntimes(workspaceID: id)
            updateActiveSessions { VoiceMuxActiveSessionCollection.removeWorkspace(id, from: &$0) }
            updateLibrary(try await dependencies.profileRepository.loadSnapshot())
            setState(.library)
            scheduleLibrarySSHPrewarm(snapshot: library)
        } catch {
            transitionToFailed(error)
        }
    }

    func scheduleLibrarySSHPrewarm(snapshot: ConnectionLibrarySnapshot) {
        let activeServerIDs = VoiceMuxActiveSessionCollection.activeServerIDs(
            in: activeSessions
        )
        librarySSHPrewarmCoordinator.schedule(
            snapshot: snapshot,
            activeServerIDs: activeServerIDs,
            terminalSettings: effectiveTerminalSettingsProvider(for: snapshot.servers),
            currentContext: { [weak self] in
                guard let self else { return nil }
                return VoiceMuxLibrarySSHPrewarmCurrentContext(
                    snapshot: library,
                    isLibraryVisible: state == .library && connectionSetup == nil,
                    activeServerIDs: VoiceMuxActiveSessionCollection.activeServerIDs(
                        in: activeSessions
                    ),
                    terminalSettings: effectiveTerminalSettingsProvider(for: library.servers)
                )
            },
            onEligibleTarget: { [weak self] target in
                self?.prepareTmuxTransport(for: target, reason: .library)
            }
        )
    }

    /// Each server's effective settings as they are now, to read off the main actor.
    private func effectiveTerminalSettingsProvider(
        for servers: [SavedServer]
    ) -> VoiceMuxLibrarySSHPrewarmCoordinator.TerminalSettingsProvider {
        let byServer = Dictionary(
            servers.map { ($0.id, effectiveTerminalSettings(serverID: $0.id)) },
            uniquingKeysWith: { first, _ in first }
        )
        let fallback = effectiveTerminalSettings(serverID: nil)
        return { byServer[$0] ?? fallback }
    }

    func cancelLibrarySSHPrewarm() {
        librarySSHPrewarmCoordinator.cancel()
    }
}
