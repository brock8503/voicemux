import Foundation

// The app going to the background ends the conversation, and its end line shows again on return.
extension AgentSession {
    /// Ends the conversation as its red X does, for the app going to the background: a full-screen one goes back to
    /// the dock, whose end line says it ended. Set first, as `end` bumps `conversation` before its teardown.
    func endForBackground() async {
        endedForBackground = conversation + 1
        if presentation != .hidden { presentation = .docked }
        await end()
    }

    /// Back from the background: the end line of the conversation it ended shows for its while again, as its timer
    /// ran out while the app was away. Nothing once another conversation has started.
    func showEndLineAfterBackground() {
        guard let ended = endedForBackground else { return }
        endedForBackground = nil
        guard ended == conversation, case .ended = phase else { return }
        if presentation == .docked { hideAfterEnding() } else { presentation = .docked }
    }
}
