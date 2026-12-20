#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The client's pauses of panes, which the simulated transport ends, and the picture race.
extension SimulatedTmuxControlTransport {
    /// Ends each pause the client began since `before` `clientPauseLimit` later, should its continue not have come.
    func limitClientPauses(from before: Set<UInt64>) {
        for pane in server.clientPausedPanes.subtracting(before) {
            clientPauseCount += 1
            let number = clientPauseCount
            clientPauseNumbers[pane] = number
            Task {
                try? await Task.sleep(for: Self.clientPauseLimit)
                guard self.clientPauseNumbers[pane] == number else { return }
                self.server.clientPausedPanes.remove(pane)
            }
        }
    }

    /// The longest a client's pause lasts without its continue: tmux keeps it, but a test shouldn't lose a pane to a
    /// continue that never came.
    static let clientPauseLimit: Duration = .seconds(5)

    /// `text` without the `%output` lines of the panes the client has paused, which tmux drops.
    func droppingClientPausedOutput(_ text: String) -> String {
        let paused = server.clientPausedPanes.map { "%output %\($0) " }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in !paused.contains { line.hasPrefix($0) } }
            .joined(separator: "\n")
    }
}
#endif
