import Foundation

// A send or dictation that failed is a toast at the top (`VoiceMuxToastQueue`), not a line under the draft.
extension GhosttyComposerModel {
    /// Nothing heard is a warning: the microphone worked. A dictation started again takes it away.
    func dictationFailed(_ message: String) {
        dictationFailure = message
        toasts.post(message.hasPrefix("No speech") ? .warning : .error, message)
    }

    /// The text reached the pane; only its Enter is in doubt.
    func couldNotFinishSending(to label: String?) {
        let place = label.map { "“\($0)”" } ?? "the terminal"
        toasts.post(.warning, "Couldn’t finish sending. Check \(place).")
    }
}
