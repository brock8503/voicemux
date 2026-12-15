import Foundation

// A pane whose program has exited stays on screen when tmux's remain-on-exit is on, and refuses input. Typing into
// one failed with "tmux didn't take the text.", which doesn't tell the agent what to do about it.
extension VoiceMuxAppControl {
    /// The failure for input tmux refused in `paneID`: that its program has exited, when tmux says the pane is dead;
    /// else `fallback`.
    func inputRefused(by paneID: TmuxPaneID, _ tmux: TmuxTerminal, else fallback: String) async -> AgentControlError {
        await paneState(paneID, tmux)?.dead == true ? Self.deadPane(paneID) : .failed(fallback)
    }

    /// Readies `paneID` for keys with one question to tmux, before send_keys and run_command send any. A dead pane
    /// throws that its program has exited: tmux takes send-keys to one without an error and drops the keys (the
    /// live pass, 2026-12-13). A pane in a mode, such as copy mode, leaves it first: the mode takes the keys, so
    /// send_keys drove the mode, and run_command's C-e C-u were lost before its paste (which leaves the mode itself)
    /// and Enter ran the prompt's old text joined to the command (user OK 2026-12-14, exit copy mode then type).
    /// When tmux can't say, the keys go ahead as before.
    func readyForInput(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async throws {
        guard let state = await paneState(paneID, tmux) else { return }
        if state.dead { throw Self.deadPane(paneID) }
        guard state.inMode else { return }
        let pane = Self.paneID(paneID)
        do {
            // Leaves every mode; `send-keys -X cancel` refuses clock and tree modes.
            _ = try await tmux.session.runTmuxCommand("copy-mode -q -t \(pane)")
            VoiceMuxLog.info(.agent, "tool.leftPaneMode")
        } catch {
            let kind = (error as? TmuxCommandError).map(Self.logKind) ?? "other"
            VoiceMuxLog.error(.agent, "tool.leavePaneModeFailed", ["error": kind])
            throw AgentControlError.failed(
                "Pane \(pane) is showing a tmux mode such as copy mode and didn't leave it, so input would go to the "
                    + "mode rather than its program. Ask the user to leave the mode."
            )
        }
    }

    /// Whether tmux says `paneID` is dead and whether it is in a mode; nil when tmux can't say.
    private func paneState(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async -> (dead: Bool, inMode: Bool)? {
        let query = "display-message -p -t \(Self.paneID(paneID)) '#{pane_dead} #{pane_in_mode}'"
        guard let answer = try? await tmux.session.runTmuxCommand(query) else { return nil }
        let fields = answer.split(whereSeparator: \.isWhitespace)
        return (dead: fields.first == "1", inMode: fields.dropFirst().first == "1")
    }

    private static func deadPane(_ id: TmuxPaneID) -> AgentControlError {
        let pane = paneID(id)
        VoiceMuxLog.info(.agent, "tool.inputToDeadPane")
        return .failed(
            "Pane \(pane)'s program has exited, so it takes no input. Close it with close_pane, start its program "
                + "again by running `tmux respawn-pane -t \(pane)` in another pane with run_command, or use another "
                + "pane."
        )
    }
}
