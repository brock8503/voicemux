import Foundation

// Pinching a terminal to resize its text.
extension VoiceMuxRootModel {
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
        case .changed(let scale): textPinchChanged(id, scale: scale, runtime: runtime)
        case .ended: textPinchEnded(id, runtime: runtime)
        }
    }

    /// Draws the size the pinch has reached, from the size drawn when it began, with a tick at each new size.
    private func textPinchChanged(_ id: SavedWorkspace.ID, scale: CGFloat, runtime: TerminalRuntime) {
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
    }

    /// Saves the size the pinch ended at as the terminal's own, or, when it ended where it began, goes back to it.
    private func textPinchEnded(_ id: SavedWorkspace.ID, runtime: TerminalRuntime) {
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
