import Combine
import Foundation
import SwiftUI

// The input surface's items, the focused pane's profile, the shown screens and shell history.
extension VoiceMuxRootModel {
    /// Follows the shortcut store, whose shortcuts the toolbar's device additions name.
    func setDeviceShortcuts(_ shortcuts: [Shortcut]) {
        guard deviceShortcuts != shortcuts else { return }
        deviceShortcuts = shortcuts
    }

    /// Follows the shortcut store's tmux aliases hidden from the palette.
    func setTmuxHiddenAliasKeys(_ keys: [String]) {
        tmuxHiddenAliasKeys = keys
    }

    /// The toolbar of a session on `serverID`: the server's tmux list, else this device's keys, then this
    /// device's additions, for the app in the session's focused pane (`profile`; the server's `default` list when
    /// it names no profile).
    func toolbarItems(serverID: UUID, profile: String? = nil) -> [InputSurfaceItem] {
        inputSurfaceItems(.toolbar, serverID: serverID, profile: profile)
    }

    /// The composer row of a session on `serverID`, resolved as its toolbar is; it may be empty.
    func composerItems(serverID: UUID, profile: String? = nil) -> [InputSurfaceItem] {
        inputSurfaceItems(.composer, serverID: serverID, profile: profile)
    }

    private func inputSurfaceItems(
        _ kind: TmuxInputSurfaceKind,
        serverID: UUID,
        profile: String?
    ) -> [InputSurfaceItem] {
        InputSurfaceResolver.items(
            kind: kind,
            profile: profile,
            config: tmuxConfigs[serverID],
            settings: effectiveTerminalSettings(serverID: serverID),
            shortcuts: deviceShortcuts
        )
    }

    /// The app in the session's focused pane, which names its toolbar profile; nil until the pane's app is known.
    func focusedProfile(for session: ActiveTerminalSession) -> String? {
        // The pane's app lives on the screen model, outside this model's observation; reading the revision makes a
        // view that asks here redraw when the app changes.
        _ = focusedPaneAppRevision
        guard case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] else { return nil }
        return model.focusedPaneApp
    }

    var activeTerminalScreenEntries: [ActiveTerminalScreenEntry] {
        activeSessions.map { session in
            let runtime = terminalRuntime(for: session)
            let serverTarget = runtime.target
            let serverID = session.target.server.id
            let profile = focusedProfile(for: session)
            return ActiveTerminalScreenEntry(
                session: session,
                toolbarItems: toolbarItems(serverID: serverID, profile: profile),
                composerItems: composerItems(serverID: serverID, profile: profile),
                tmuxConfig: tmuxConfigs[serverID].map { TmuxSessionConfig(serverID: serverID, config: $0) },
                runtime: runtime,
                reconnectCarryover: reconnectCarryover(for: session.id),
                attachmentTransferServiceFactory: { [dependencies, serverTarget] in
                    dependencies.makeAttachmentTransferService(for: serverTarget)
                },
                terminalPreviewClientFactory: { [dependencies, serverTarget] in
                    dependencies.makeTerminalPreviewClient(for: serverTarget)
                },
                shellHistory: shellHistorySource(for: session, runtime: runtime)
            )
        }
    }

    private func shellHistorySource(for session: ActiveTerminalSession, runtime: TerminalRuntime) -> ShellHistorySource {
        let id = session.id
        let target = runtime.target
        let cache = shellHistoryCaches[id] ?? {
            let cache = ShellHistoryCache(
                limit: terminalSettings.shellHistoryLimit,
                paneCurrentCommand: { [weak self] pane in
                    guard let self,
                          let session = self.activeSessions.first(where: { $0.id == id }),
                          case .tmux(let model)? = self.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
                    else { throw TmuxSessionController.PaneCurrentDirectoryError.paneUnavailable }
                    return try await model.paneCurrentCommand(pane)
                },
                // The controller those lookups reach: a reconnect brings another runtime, and with it another.
                connection: { [weak self] in
                    guard let self,
                          let session = self.activeSessions.first(where: { $0.id == id }),
                          case .tmux(let model)? = self.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)],
                          let controller = model.session
                    else { return nil }
                    return ObjectIdentifier(controller)
                },
                read: { [dependencies] shell, limit in
                    try await dependencies.readShellHistory(for: target, shell: shell, limit: limit)
                }
            )
            shellHistoryCaches[id] = cache
            return cache
        }()
        // The pane's prompt hook, or Enter sent to it, reads its history again.
        switch runtime {
        case .tmux(let model):
            model.onShellHistoryBump = { [weak cache] pane, value in cache?.historyBumped(pane, value: value) }
            model.onEnterSent = { [weak cache] pane in cache?.enterSent(pane) }
            model.onShellHistoryPaneAppChange = { [weak cache] pane in cache?.paneAppChanged(pane) }
            model.onShellHistoryPanes = { [weak cache] panes in cache?.keepPanes(panes) }
            model.onShellHistoryServer = { [weak cache] server in cache?.attached(to: server) }
        }
        return ShellHistorySource(
            cache: cache,
            serverName: target.server.displayName,
            focusedPane: {
                switch runtime {
                case .tmux(let model): model.focusedPaneID
                }
            }
        )
    }

    func setShellHistoryHookSupport(_ supported: Bool, serverID: SavedServer.ID) {
        if supported {
            shellHistoryHookUnsupportedServerIDs.remove(serverID)
        } else {
            shellHistoryHookUnsupportedServerIDs.insert(serverID)
        }
    }

    /// Whether Settings offers Set Up Instant History for `serverID`'s sessions: not where its tmux refused the hook's
    /// subscription. With no server, or one not attached to yet, it's offered.
    func offersShellHistoryHookSetUp(serverID: SavedServer.ID?) -> Bool {
        guard let serverID else { return true }
        return !shellHistoryHookUnsupportedServerIDs.contains(serverID)
    }
}
