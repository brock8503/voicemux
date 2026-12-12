import Foundation

// Pinching a terminal to resize its text.
extension VoiceMuxRootModel {
    /// The reconnected session's new screen has drawn its panes, so the last screen it kept gives way to it and
    /// what was typed meanwhile is offered. Until then the last screen stays, even once connected, so the user
    /// never sees an empty, opening screen, and keys keep going to the held input.
    /// A pinch to resize text on `id`'s terminal: it starts at the size the terminal draws at, and the terminal draws
    /// each whole-point size the pinch reaches (`TerminalSettings.pinchedFontSize`) with no resize. At the end the
    /// size is saved as the terminal's own (`TerminalSettings.pinchedFontSize`), which resizes the window once;
    /// Settings' Font size and the app's text stay as they are.
    func handleTerminalTextPinch(_ id: SavedWorkspace.ID, _ pinch: GhosttyTextPinch) {
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else {
            textPinch = nil
            return
        }
        switch pinch {
        case .changed(let scale):
            if textPinch?.id != id {
                let drawn = runtime.drawnTerminalFontSize ?? TerminalSettings.defaultExplicitFontSize
                let start = TerminalSettings.pinchedFontSize(from: drawn, scale: 1)
                textPinch = (id, start, start)
            }
            guard let current = textPinch else { return }
            let size = TerminalSettings.pinchedFontSize(from: current.start, scale: scale)
            guard size != current.shown else { return }
            do {
                try runtime.previewTerminalFontSize(size)
            } catch {
                VoiceMuxLog.error(.settings, "textPinch.previewFailed", error: error)
                return
            }
            textPinch = (id, current.start, size)
            Haptic.selection()
        case .ended:
            guard let current = textPinch, current.id == id else { return }
            textPinch = nil
            guard current.shown != current.start else {
                do {
                    try runtime.previewTerminalFontSize(nil)
                } catch {
                    VoiceMuxLog.error(.settings, "textPinch.restoreFailed", error: error)
                }
                return
            }
            Task {
                await updateTerminalSettings { $0.pinchedFontSize = current.shown }
                // A size that wasn't saved isn't kept: the terminal goes back to the saved size, which tmux has.
                guard terminalSettingsSaveFailed else { return }
                do {
                    try runtime.previewTerminalFontSize(nil)
                } catch {
                    VoiceMuxLog.error(.settings, "textPinch.restoreFailed", error: error)
                }
            }
        }
    }
}
