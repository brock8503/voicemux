import Foundation

// A pane whose program has exited stays on screen when tmux's remain-on-exit is on, and refuses input. Typing into
// one failed with "tmux didn't take the text.", which doesn't tell the agent what to do about it.
extension VoiceMuxAppControl {
    /// The failure for input tmux refused in `paneID`: that its program has exited, when tmux says the pane is dead;
    /// else `fallback`.
    func inputRefused(by paneID: TmuxPaneID, _ tmux: TmuxTerminal, else fallback: String) async -> AgentControlError {
        let pane = Self.paneID(paneID)
        guard let answer = try? await tmux.session.runTmuxCommand("display-message -p -t \(pane) '#{pane_dead}'"),
              answer.trimmingCharacters(in: .whitespacesAndNewlines) == "1" else { return .failed(fallback) }
        VoiceMuxLog.info(.agent, "tool.inputToDeadPane")
        return .failed(
            "Pane \(pane)'s program has exited, so it takes no input. Close it with close_pane, start its program "
                + "again by running `tmux respawn-pane -t \(pane)` in another pane with run_command, or use another "
                + "pane."
        )
    }
}
