#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// A picture whose last chunk a slow link holds, and what tmux does with it at the client's `pause-after` age.
extension SimulatedTmuxControlTransport {
    /// Starts the held picture `heldPictureStart` after the client's last capture of its pane, so it comes once the
    /// pane has hydrated and taken the client's size, not in the middle of a recapture.
    func startHeldPictureOnceSettled() {
        heldPictureCaptures += 1
        let capture = heldPictureCaptures
        Task {
            try? await Task.sleep(for: Self.heldPictureStart)
            guard !self.finished, self.heldPictureCaptures == capture else { return }
            self.startHeldPicture()
        }
    }

    /// Once the client has hydrated the first pane, its program runs kitty-img: the upload's first chunk comes at once
    /// and its last `pictureHeld` late, as over a slow link. tmux pauses the pane once its output is older than the
    /// client's `pause-after` age and drops the rest of the upload and the placeholders after it, though the pane
    /// keeps them for a capture; with a longer age the rest comes as `%extended-output`, with its age.
    func startHeldPicture() {
        guard let held = server.pictureHeld, let id = server.lostPictureID, let pane = server.windows.first?.panes.first
        else { return }
        let (first, last) = SimulatedTmuxServer.pictureUploadInTwo(id: id, placed: true)
        Task {
            // The program runs below the pane's lines, so not before they are printed.
            while self.server.scrollbackLines > 0, !self.server.hasPrinted {
                try? await Task.sleep(for: .milliseconds(100))
                guard !self.finished else { return }
            }
            self.yield("%output %\(pane) $ kitty-img photo.png\\015\\012\(first)\n")
            // The client reads the first chunk, and may ask tmux for a longer age, before the hold passes its own.
            try? await Task.sleep(for: .seconds(1))
            guard !self.finished else { return }
            self.server.picturePrinted = true
            if let age = self.server.pauseAfter, age < held {
                self.pausedPanes.insert(pane)
                self.yield("%pause %\(pane)\n")
                return
            }
            let header = self.server.pauseAfter == nil
                ? "%output %\(pane) " : "%extended-output %\(pane) \(Int(held / .milliseconds(1))) : "
            self.yield(header + last + SimulatedTmuxServer.picturePlaceholderRows(id: id) + "$ \n")
        }
    }

    /// How long after the client's last capture of the pane the held picture's program runs.
    static let heldPictureStart: Duration = .milliseconds(1500)
}
#endif
