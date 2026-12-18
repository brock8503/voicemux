import Foundation

/// When a kept `LastTerminal` opens: once, at the first `.active` after launch with the library loaded, whichever comes
/// second; until then launch stays on its loading screen. Never in the background, where iOS can launch or prewarm
/// the app unseen and an attach would resize the session under the user's other clients.
struct LastTerminalReopen {
    private var pending: LastTerminal?
    private var hasLoaded = false
    private var isActive = false

    /// The library has loaded with `terminal` kept; returns it if it should open now.
    mutating func loaded(_ terminal: LastTerminal?) -> LastTerminal? {
        pending = terminal
        hasLoaded = true
        return due()
    }

    /// The app came to the front or left it; returns the kept terminal if it should open now.
    mutating func phase(isActive: Bool) -> LastTerminal? {
        self.isActive = isActive
        return due()
    }

    private mutating func due() -> LastTerminal? {
        guard hasLoaded, isActive, let terminal = pending else { return nil }
        pending = nil
        return terminal
    }
}

// Opening the terminal that was in front when iOS killed the app in the background, as if its Recent row were tapped.
extension VoiceMuxRootModel {
    /// Keeps the terminal in front as the app goes to the background, forgets it on return (a kill in front, such
    /// as a crash, never reopens anything), and opens a kept one when it's due.
    func noteLifecyclePhaseForReopen(_ phase: GhosttyAppLifecyclePhase) {
        guard let store = dependencies.lastTerminal else { return }
        switch phase {
        case .background:
            store.remember(frontTerminalWorkspace.map { LastTerminal($0, theme: frontTerminalTheme) })
            _ = lastTerminalReopen.phase(isActive: false)
        case .inactive:
            _ = lastTerminalReopen.phase(isActive: false)
        case .active:
            store.remember(nil)
            reopen(lastTerminalReopen.phase(isActive: true))
        }
    }

    /// Takes the kept terminal once the library has loaded. True when it names a saved session: launch then stays on
    /// its loading screen until the terminal opens, so Home never shows first, and it opens now if the app is in front.
    func holdLaunchForLastTerminal() -> Bool {
        guard let store = dependencies.lastTerminal, let terminal = store.take(), workspace(for: terminal) != nil
        else { return false }
        reopen(lastTerminalReopen.loaded(terminal))
        return true
    }

    /// The scene's phase during launch, before the shell that reports it is built.
    func noteLaunchPhaseForReopen(isActive: Bool) {
        reopen(lastTerminalReopen.phase(isActive: isActive))
    }

    private var frontTerminalWorkspace: SavedWorkspace? {
        guard case .terminal(let id) = state else { return nil }
        return activeSessions.first { $0.id == id }?.target.workspace
    }

    /// The theme the terminal in front wears, kept with it for the launch that reopens it.
    private var frontTerminalTheme: TerminalTheme? {
        guard case .terminal(let id) = state else { return nil }
        return activeSessions.first { $0.id == id }?.target.terminalSettings.theme
    }

    private func workspace(for terminal: LastTerminal) -> SavedWorkspace? {
        library.workspaces(for: terminal.serverID).first(where: terminal.matches)
    }

    private func reopen(_ terminal: LastTerminal?) {
        guard let terminal else { return }
        guard state == .loading, connectionSetup == nil, let workspace = workspace(for: terminal) else {
            VoiceMuxLog.info(.app, "reopen.skipped")
            if state == .loading { setState(.library) }
            return
        }
        VoiceMuxLog.info(.app, "reopen.begin", ["workspace_id": workspace.id.uuidString])
        Task {
            await connect(to: workspace.id, quietly: true)
            // A quiet failure opened nothing, so launch ends on Home after all.
            if state == .loading { setState(.library) }
        }
    }
}
