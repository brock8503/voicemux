import Foundation

// focus_window and focus_pane answer with the screen state, which follows tmux's notifications: they arrive a round
// trip after the switch was asked for, so the state is read once tmux has told the app.
extension VoiceMuxAppControl {
    /// How long a switch may take to show before the state is read as it is.
    static let focusWait: Duration = .seconds(2)

    func waitForFocus(window: String?, pane: String?) async {
        let deadline = ContinuousClock.now + Self.focusWait
        while !isFocused(window: window, pane: pane) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                VoiceMuxLog.warning(.agent, "tool.focusNotShown", ["kind": window == nil ? "pane" : "window"])
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Whether the shown session's active window is `window` (and its active pane `pane`); true when there's no
    /// tmux terminal or the argument doesn't resolve, as there is then nothing to wait for.
    private func isFocused(window: String?, pane: String?) -> Bool {
        guard case .tmux(let tmux)? = try? requireTerminal().backend else { return true }
        let topology = tmux.topology
        if let window {
            guard let windowID = try? resolveTmuxWindow(window, tmux) else { return true }
            return topology.activeWindowID == windowID
        }
        if let pane {
            guard let paneID = try? resolveTmuxPane(pane, tmux),
                  let paneWindow = topology.panes.first(where: { $0.id == paneID })?.windowID else { return true }
            let active = topology.windows.first { $0.id == topology.activeWindowID }
            return topology.activeWindowID == paneWindow && active?.activePaneID == paneID
        }
        return true
    }
}

extension VoiceMuxToolCatalog {
    /// focus_window's answer: the screen state once it shows `window` focused.
    @MainActor static func focusing(
        window: String, _ control: any VoiceMuxAppControlling
    ) async throws -> AgentToolOutput {
        try control.focusWindow(window)
        await control.waitForFocus(window: window, pane: nil)
        return try screenOutput(control)
    }

    /// focus_pane's answer: the screen state once it shows `pane` focused.
    @MainActor static func focusing(
        pane: String, _ control: any VoiceMuxAppControlling
    ) async throws -> AgentToolOutput {
        try control.focusPane(pane)
        await control.waitForFocus(window: nil, pane: pane)
        return try screenOutput(control)
    }
}
