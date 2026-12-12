import Foundation

/// Whether a pane's program reprints its screen when tmux gives the pane a new size, so a switch to the pane waits
/// for that reprint (`GhosttyRedrawSettle.awaitsSwitchReprint`). A full-screen program redraws for the size; a shell
/// at its prompt, or any program on the primary screen that only prints lines, doesn't, and Ghostty rewraps the
/// pane's rows itself, so the switch shows the pane as soon as the size reaches it. Waiting for a reprint that never
/// comes held a shell pane for a second (`switchOutputWait`) on a phone.
///
/// A pane on its alternate screen waits. Otherwise a shell (`AgentApprovalPolicy.isShell`) doesn't; any other
/// program waits unless a hold over an earlier size saw it not reprint, and the pane forgets what it saw when its
/// program changes. pi and Claude Code (Ink) reprint on the primary screen, so they wait from their first switch.
struct GhosttySwitchReprintPolicy: Equatable {
    /// The pane's foreground program, as tmux names it (`#{pane_current_command}`); nil until known.
    private(set) var program: String?
    /// Whether the program reprinted for the last size a hold waited over; nil until a hold saw one.
    private(set) var reprints: Bool?

    /// The pane's program is `name`: a new one forgets whether the old one reprinted.
    mutating func noteProgram(_ name: String?) {
        guard name != program else { return }
        program = name
        reprints = nil
    }

    /// A hold over the pane ended: one that waited for a reprint at tmux's new size tells whether the program
    /// reprints. Output tells that it does; the wait running out with none, that it doesn't, but only over a size
    /// that `changedWidth`: Claude Code (Ink) draws nothing for a new height alone, and a switch, which widens the
    /// pane, would then never wait for its reprint. Nor during a hold over a pane tmux paused: the client's recapture
    /// can hold the reprint, which then never comes as output (Claude Code's, on a phone, behind a recapture of 1 s).
    /// A hold the user's input or the app leaving the foreground ended tells nothing.
    mutating func noteHoldEnded(_ summary: GhosttyRedrawSettle.Summary, changedWidth: Bool) {
        guard summary.awaitedResizeReprint else { return }
        if summary.firstOutput != nil {
            reprints = true
        } else if summary.ending == .noOutput, changedWidth, !summary.recaptured {
            reprints = false
        }
    }

    /// Whether a switch to the pane waits for its program to reprint at the size tmux gave it for the switch.
    func awaitsReprint(isOnAlternateScreen: Bool) -> Bool {
        if isOnAlternateScreen { return true }
        if AgentApprovalPolicy.isShell(program) { return false }
        return reprints ?? true
    }
}
