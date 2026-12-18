import Foundation

// The recorder in the app: what it records from the root, the History it gives the navigation menu, and going back.
extension TmuxPlaceRecorder {
    /// How long going to a place waits for its session to show, a connection setup included.
    static let tripWait: TimeInterval = 60

    /// Records the shown session's place, and forgets the places on servers no longer saved.
    func arrive(at session: ActiveTerminalSession, runtime: TerminalRuntime?, library: ConnectionLibrarySnapshot) {
        let servers = Set(library.servers.map(\.id))
        forget { !servers.contains($0.serverID) }
        guard case .tmux(let screen)? = runtime, let topology = screen.session?.topology else { return }
        let serverID = session.target.server.id
        label(TmuxPlace.labels(
            serverID: serverID,
            topology: topology,
            paneIndexes: screen.terminalScreenAdapter.paneIndexes
        ))
        guard var place = TmuxPlace(serverID: serverID, topology: topology) else { return }
        place.workspaceID = session.id
        arrive(at: place)
    }

    /// The History the navigation menu shows: the places, going back to one, and Flip.
    func navigationHistory(model: VoiceMuxRootModel) -> TerminalNavigationHistory {
        let sessions = Self.sessions(model)
        let entries = history.navigationEntries(in: sessions, labels: labels, now: Date())
        var navigation = TerminalNavigationHistory(entries: entries)
        navigation.open = { [weak self, weak model] entry in
            guard let model else { return }
            self?.go(
                to: TmuxPlace(
                    serverID: entry.serverID, sessionName: entry.sessionName,
                    windowID: entry.tmuxWindowID, paneID: entry.lastPaneID ?? ""
                ),
                route: entry.route,
                model: model
            )
        }
        navigation.edit = navigation.open
        if let target = history.flipDestination(in: sessions), let route = sessions.route(of: target)?.route {
            navigation.flip = { [weak self, weak model] in
                guard let model else { return }
                self?.go(to: target, route: route, model: model)
            }
        }
        return navigation
    }

    /// Opens `place`'s session, then once it shows, selects the place's pane, or its window when the pane is gone.
    func go(to place: TmuxPlace, route: TerminalNavigationSession.Route, model: VoiceMuxRootModel) {
        trip?.cancel()
        trip = Task { [weak model] in
            guard let model else { return }
            switch route {
            case .active(let id):
                model.showActiveSession(id)
            case .recent(let id):
                await model.connect(to: id)
            case .available(let identity):
                await model.connectToDiscoveredSession(identity.locator, on: identity.serverID)
            }
            let deadline = Date().addingTimeInterval(Self.tripWait)
            while !Task.isCancelled {
                if let screen = Self.shownScreen(model, showing: place) {
                    Self.select(place, in: screen)
                    return
                }
                guard Date() < deadline else {
                    VoiceMuxLog.info(.tmux, "placeHistory.tripTimedOut")
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private static func sessions(_ model: VoiceMuxRootModel) -> TmuxPlaceSessions {
        let open = model.activeSessions.map { session -> TmuxPlaceSessions.Open in
            guard case .tmux(let screen)? = model.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] else {
                return TmuxPlaceSessions.Open(
                    id: session.id, serverID: session.target.server.id,
                    sessionName: session.target.workspace.sessionName, topology: nil
                )
            }
            let topology = screen.session?.topology
            return TmuxPlaceSessions.Open(
                id: session.id,
                serverID: session.target.server.id,
                sessionName: topology?.sessionName ?? session.target.workspace.sessionName,
                topology: topology,
                paneIndexes: screen.terminalScreenAdapter.paneIndexes,
                agentStates: screen.terminalScreenAdapter.paneAgentStates
            )
        }
        let discovered = model.sessionDiscoveries.mapValues { Set($0[.tmux].sessions.map(\.name)) }
        return TmuxPlaceSessions(open: open, saved: model.library.workspaces, discovered: discovered)
    }

    /// The shown session's screen once it is `place`'s session with its windows known.
    private static func shownScreen(_ model: VoiceMuxRootModel, showing place: TmuxPlace) -> TmuxScreenModel? {
        guard case .terminal(let id) = model.state,
              let session = model.activeSessions.first(where: { $0.id == id }),
              session.target.server.id == place.serverID,
              case .tmux(let screen)? = model.terminalRuntimes[TerminalRuntimeAttemptKey(session: session)],
              screen.session?.topology?.sessionName == place.sessionName
        else { return nil }
        return screen
    }

    private static func select(_ place: TmuxPlace, in screen: TmuxScreenModel) {
        guard let topology = screen.session?.topology else { return }
        let adapter = screen.terminalScreenAdapter
        let outcome: GhosttyTerminalActionOutcome
        if let paneID = TmuxPlace.tmuxPaneID(place.paneID),
           topology.panes.contains(where: { $0.id == paneID }),
           let surfaceID = adapter.surfaceID(forPane: paneID) {
            outcome = adapter.focusPane(surfaceID)
        } else if let windowID = TmuxPlace.tmuxWindowID(place.windowID),
                  let topLevelID = adapter.topLevelID(forWindow: windowID) {
            outcome = adapter.focusTopLevel(topLevelID)
        } else {
            // The window is gone: the session stays on its current window.
            return
        }
        if !outcome.isHandled { VoiceMuxLog.warning(.tmux, "placeHistory.selectUnhandled") }
    }
}
