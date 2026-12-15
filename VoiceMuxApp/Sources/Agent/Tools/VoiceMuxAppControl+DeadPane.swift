import Foundation

// A pane whose program has exited stays on screen when tmux's remain-on-exit is on, and refuses input. Typing into
// one failed with "tmux didn't take the text.", which doesn't tell the agent what to do about it.
extension VoiceMuxAppControl {
    /// The failure for input tmux refused in `paneID`: that its program has exited, when tmux says the pane is dead;
    /// else `fallback`.
    func inputRefused(by paneID: TmuxPaneID, _ tmux: TmuxTerminal, else fallback: String) async -> AgentControlError {
        await deadPaneFailure(paneID, tmux) ?? .failed(fallback)
    }

    /// That `paneID`'s program has exited, when tmux says the pane is dead; nil when it is alive or tmux can't say.
    /// send_keys asks first: tmux takes send-keys to a dead pane without an error and drops the keys, so the call
    /// answered ok though nothing happened (the live pass, 2026-12-13).
    func deadPaneFailure(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async -> AgentControlError? {
        let pane = Self.paneID(paneID)
        guard let answer = try? await tmux.session.runTmuxCommand("display-message -p -t \(pane) '#{pane_dead}'"),
              answer.trimmingCharacters(in: .whitespacesAndNewlines) == "1" else { return nil }
        VoiceMuxLog.info(.agent, "tool.inputToDeadPane")
        return .failed(
            "Pane \(pane)'s program has exited, so it takes no input. Close it with close_pane, start its program "
                + "again by running `tmux respawn-pane -t \(pane)` in another pane with run_command, or use another "
                + "pane."
        )
    }
}
