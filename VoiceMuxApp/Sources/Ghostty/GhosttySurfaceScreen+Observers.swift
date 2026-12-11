import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// The screen's state observers, kept out of `body`'s modifier chain so each half type-checks
    /// in reasonable time on slower machines.
    @ViewBuilder
    func observingTerminalState(
        _ content: some View,
        screenProjection: GhosttyTerminalScreenPresentationProjection,
        interactionProjection: GhosttyTerminalInteractionProjection
    ) -> some View {
        content
        .onChange(of: attachmentPhotoSelections) { _, items in
            guard !items.isEmpty else { return }
            attachmentPhotoSelections = []
            handleAttachmentPhotoSelection(items)
        }
        .onChange(of: composer.attachments) { _, attachments in
            guard isSelected else { return }
            composer.clearStatusMessage()
            if attachments.isEmpty {
                attachmentPreviewRequest = nil
            }
        }
        .onChange(of: interactionProjection.selectedActiveLeafID) { _, activeLeafID in
            handleActiveLeafChange(activeLeafID)
        }
        .onReceive(composerUpdates) { _ in
            composerRevision &+= 1
#if DEBUG
            GhosttySurfaceScreenPerfProbe.beginComposerUpdatePassIfNeeded()
#endif
        }
        .onChange(of: isTerminalInputAvailable) { _, isInputAvailable in
            handleTerminalCoverInputAvailabilityChange(isInputAvailable)
        }
        .onChange(of: inputCoordinator.keyboardMode) { _, mode in
            // Sizes reported while the software keyboard is up are
            // transient; flag them so reconnects carry the settled
            // viewport (the mode flips before the layout changes,
            // so the hint always precedes the affected report).
            model.setViewportStabilityHint(stable: mode == .hidden)
            if mode == .hidden, terminalCoverPhase.isRestoringKeyboard {
                cancelTerminalCoverKeyboardRestoration(reason: "keyboardHidden")
            }
        }
        .onChange(of: model.commandFailureEvent) { _, event in
            handleCommandFailureEvent(event)
        }
#if DEBUG
        .task {
            await attachUITestVideoOnceTheComposerOpens()
        }
#endif
    }
}
