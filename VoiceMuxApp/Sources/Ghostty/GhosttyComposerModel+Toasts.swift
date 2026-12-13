import UIKit

// A send or dictation that failed is a toast at the top (`VoiceMuxToastQueue`), not a line under the draft.
extension GhosttyComposerModel {
    /// Nothing heard is a warning: the microphone worked. A dictation started again takes it away.
    func dictationFailed(_ message: String) {
        dictationFailure = message
        let severity: ErrorSeverity = message.hasPrefix("No speech") ? .warning : .error
        toasts.post(severity, message, action: Self.settingsAction(for: message))
    }

    /// A permission that is off is turned on in Settings: its toast goes there, as the agent's microphone banner does.
    private static func settingsAction(for message: String) -> VoiceMuxToastItem.Action? {
        let denials = [
            GhosttyComposerDictationController.microphoneDeniedMessage,
            GhosttyComposerDictationController.speechRecognitionDeniedMessage
        ]
        guard denials.contains(message) else { return nil }
        return .init(title: "Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }

    /// The text reached the pane; only its Enter is in doubt.
    func couldNotFinishSending(to label: String?) {
        let place = label.map { "“\($0)”" } ?? "the terminal"
        toasts.post(.warning, "Couldn’t finish sending. Check \(place).")
    }
}
