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

    /// As the phone's log showed: the pane hydrated at the window's old size, and the app asked to put the
    /// picture's copy back while it couldn't go in yet (there, other panes' captures were still arriving). What it
    /// waited for ended in the same read as tmux giving the window the client's size, so the copy went in as the
    /// client began to recapture the pane, which drops the pane's output. Here the windows keep their size until
    /// then, the pane's program starts another upload once the pane is captured, which the copy waits for, and its
    /// last chunk comes five seconds later with the client's size.
    func startPictureRace(pane: UInt64) {
        let (first, last) = SimulatedTmuxServer.pictureUploadInTwo(id: 99)
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !self.finished else { return }
            self.yield("%output %\(pane) \(first)\n")
            try? await Task.sleep(for: .seconds(5))
            guard !self.finished else { return }
            self.yield("%output %\(pane) \(last)\n" + self.server.takeClientSize())
        }
    }
}
#endif
