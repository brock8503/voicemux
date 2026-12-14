import Foundation

/// What the agent hears about a session that isn't connected, and which windows are zoomed. The live pass
/// (2026-12-13) found read_pane saying "still connecting" about a session killed on the server, and
/// get_screen_state listing that session with no windows and no word that it had ended, or that a window was
/// zoomed over panes it still listed.
extension VoiceMuxAppControl {
    /// `state` for get_screen_state, nil while connected.
    static func connection(_ state: TerminalRuntimeState) -> String? {
        switch state {
        case .connected: return nil
        case .connecting: return "connecting"
        case .reconnecting: return "reconnecting"
        case .disconnected(let reason): return reason.kind == .sessionEnded ? "ended" : "disconnected"
        }
    }

    /// Why no tool can use `session` now, nil while it is connected or connecting.
    static func unavailable(_ session: ActiveTerminalSession) -> AgentControlError? {
        guard case .disconnected(let reason) = session.runtimeState else { return nil }
        let name = session.target.workspace.sessionName
        let server = session.target.server.displayName
        guard reason.kind == .sessionEnded else {
            return .failed(
                "Session \(name) on \(server) is disconnected; the app shows why. Try again once it reconnects."
            )
        }
        return .failed(
            "Session \(name) has ended on \(server): it is no longer running. Use list_sessions and open_session "
                + "for another, or go_home."
        )
    }

    /// Whether one pane fills `windowID`, hiding the others.
    func isZoomed(_ windowID: TmuxWindowID, _ tmux: TmuxTerminal) -> Bool {
        guard let id = tmux.adapter.topLevelID(forWindow: windowID) else { return false }
        return tmux.adapter.paneSelectionSheetRenderProjection(topLevelID: id).isServerZoomed
    }
}
