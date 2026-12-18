import Foundation

/// What History knows of the sessions its places are in: the ones open on this phone, live, the saved ones, and
/// the tmux sessions each server last listed.
struct TmuxPlaceSessions {
    struct Open {
        let id: SavedWorkspace.ID
        let serverID: UUID
        /// tmux's name for it, which a rename in tmux changes.
        let sessionName: String
        let topology: TmuxSessionController.TopologySnapshot?
        var paneIndexes: [TmuxPaneID: TmuxPaneIndex] = [:]
        var agentStates: [TmuxPaneID: TerminalPaneAgentState] = [:]
    }

    var open: [Open] = []
    var saved: [SavedWorkspace] = []
    /// The tmux sessions each server last listed, by name: a session tmux moved this phone away from, or one closed
    /// here that was never saved, still runs there.
    var discovered: [UUID: Set<String>] = [:]

    /// How a place's session opens again, and whether it is open now: open, else saved, else by the server's list;
    /// nil when it is none of them, as when it ended or was deleted.
    func route(of place: TmuxPlace) -> (route: TerminalNavigationSession.Route, open: Open?)? {
        if let open = openSession(of: place) { return (.active(open.id), open) }
        let saved = saved.first {
            $0.serverID == place.serverID && $0.backend == .tmux && $0.sessionName == place.sessionName
        }
        if let saved { return (.recent(saved.id), nil) }
        guard discovered[place.serverID]?.contains(place.sessionName) == true else { return nil }
        let locator = SessionLocator(backend: .tmux, name: place.sessionName)
        return (.available(RemoteSessionIdentity(serverID: place.serverID, locator: locator)), nil)
    }

    /// The open session `place` is in. Two connections may show sessions of one name, so first the connection it
    /// was recorded in, while it still shows that session or its windows aren't known yet (its saved name may not
    /// be tmux's); then a session of its name that has its window; then any of its name.
    private func openSession(of place: TmuxPlace) -> Open? {
        let named = open.filter { $0.serverID == place.serverID && $0.sessionName == place.sessionName }
        let recorded = open.first {
            $0.id == place.workspaceID && ($0.topology == nil || $0.sessionName == place.sessionName)
        }
        let withWindow = named.first { open in
            open.topology?.windows.contains { TmuxPlace.windowID($0.id) == place.windowID } == true
        }
        return recorded ?? withWindow ?? named.first
    }
}

extension TmuxPlaceHistory {
    /// The places History lists, newest first: where the user has been, and while an arrival is still pending,
    /// the place it left first. The place on screen isn't one, so a first visit leaves History empty.
    var listed: [TmuxPlace] { (pending == nil ? [] : current.map { [$0] } ?? []) + places }

    /// Where Flip goes: `flipTarget`, or when its session is gone, the newest place left whose session isn't.
    func flipDestination(in sessions: TmuxPlaceSessions) -> TmuxPlace? {
        let candidates = (flipTarget.map { [$0] } ?? []) + places
        return candidates.first { sessions.route(of: $0) != nil }
    }

    /// The menu's entries for `listed`, each stamped a second older than the one before it so the menu's order is
    /// the history's. A place in an open session whose window is gone is left out.
    func navigationEntries(
        in sessions: TmuxPlaceSessions,
        labels: [String: TmuxPlaceRecorder.Label],
        now: Date
    ) -> [TerminalNavigationHistoryEntry] {
        listed.enumerated().compactMap { offset, place in
            guard let (route, open) = sessions.route(of: place) else { return nil }
            var entry = TerminalNavigationHistoryEntry(
                id: place.windowKey,
                serverID: place.serverID,
                route: route,
                sessionName: place.sessionName,
                tmuxWindowID: place.windowID,
                lastPaneID: place.paneID,
                index: labels[place.windowKey]?.index,
                windowName: labels[place.windowKey]?.name ?? "Window",
                lastSeen: now.addingTimeInterval(-Double(offset)),
                isConnected: open != nil
            )
            guard let open, let topology = open.topology else { return entry }
            guard let window = topology.windows.first(where: { TmuxPlace.windowID($0.id) == place.windowID })
            else { return nil }
            let panes = topology.panes.filter { $0.windowID == window.id }
            entry.windowName = window.name
            entry.index = panes.lazy.compactMap { open.paneIndexes[$0.id]?.window }.first ?? entry.index
            entry.agentStates = panes.compactMap { open.agentStates[$0.id] }
            // A pane gone since opens its window's active pane.
            if !panes.contains(where: { TmuxPlace.paneID($0.id) == place.paneID }) { entry.lastPaneID = nil }
            return entry
        }
    }
}
