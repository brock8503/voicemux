import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    func showSystemKeyboard() {
        GhosttyRuntimeTrace.flowEventIfActive("terminal.input", event: "ui.showSystemKeyboard")
        let isInputAvailable = isTerminalInputAvailable
        guard isInputAvailable else { return }

        performKeyboardChromeStateChange {
            if inputCoordinator.keyboardMode == .hidden {
                let projection = GhosttyKeyboardToggleProjection(
                    keyboardMode: inputCoordinator.keyboardMode,
                    isInputAvailable: isInputAvailable
                )
                if let request = keyboardViewportTransitionCoordinator.transitionRequest(
                    forToggle: projection
                ) {
                    _ = beginKeyboardViewportTransition(request)
                }
            }
            inputCoordinator.showSystemKeyboard(isInputAvailable: isInputAvailable)
        }
    }

    /// A tap on the kept terminal while reconnecting brings the keyboard up as a tap on the terminal does, for
    /// the held input; it selects no pane, since the kept terminal's panes belong to the ended connection.
    func handleKeptTerminalTap(shouldShowKeyboard: Bool) {
        if isExternalTextInputEditing { VoiceMuxExternalTextInput.shared.endEditing() }
        guard !isActiveComposerPresented else { return }
        if shouldShowKeyboard {
            showSystemKeyboard()
        } else {
            refocusSystemKeyboardIfActive()
        }
    }

    /// Whether the keyboard is up for the terminal, not the composer: a tap then shows the terminal's edit menu
    /// (`GhosttyTerminalTapMenu`) rather than bringing it up.
    var isTerminalKeyboardUp: Bool {
        inputCoordinator.keyboardMode == .system && inputCoordinator.keyboardOwner == .terminal
            && !isActiveComposerPresented
    }

    /// The tap menu's Paste: the clipboard's text into the terminal, as its keyboard's paste puts it, an unfinished
    /// draft given up first. Straight to the terminal: the menu's view isn't always below the first responder.
    func pasteFromTapMenu() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            VoiceMuxLog.info(.terminal, "tapMenu.pasteUnhandled", ["reason": "empty_clipboard"])
            return
        }
        guard keyboardResponderHandoff.resolveTerminalComposition(for: .cancel) != .refused,
              sendTerminalPaste(text)
        else {
            VoiceMuxLog.info(.terminal, "tapMenu.pasteUnhandled", ["reason": "refused"])
            return
        }
    }

    func handleSurfaceTap(
        _ surfaceID: UUID,
        shouldShowKeyboard: Bool
    ) {
        // A field outside the screen (the agent's composer) gives the keyboard back to the terminal tapped.
        if isExternalTextInputEditing { VoiceMuxExternalTextInput.shared.endEditing() }
        GhosttyRuntimeTrace.flowBegin(
            "terminal.input",
            event: "ui.tap.surface",
            fields: [
                "surface": ghosttyDiagnosticShortID(surfaceID),
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        guard model.focusPane(surfaceID).isHandled else {
            GhosttyRuntimeTrace.flowEndIfActive(
                "terminal.input",
                event: "ui.tap.surface.rejected",
                fields: ["surface": ghosttyDiagnosticShortID(surfaceID)]
            )
            return
        }
        let isInputAvailable = isTerminalInputAvailable
        if !isActiveComposerPresented {
            if shouldShowKeyboard {
                showSystemKeyboard()
            } else {
                refocusSystemKeyboardIfActive()
            }
        }
        GhosttyRuntimeTrace.flowEvent(
            "terminal.input",
            event: "ui.tap.surface.end",
            fields: [
                "activated": "\(isInputAvailable)",
                "keyboard_requested": "\(shouldShowKeyboard)",
            ]
        )
    }

    func handleWindowSwipe(_ direction: GhosttyRuntimeSelectionDirection) {
        let traceStartedAt = GhosttyRuntimeTrace.flowTraceEnabled ? GhosttyRuntimeTrace.nowNanos() : nil
        let didFocus = model.focusAdjacentTopLevel(direction).isHandled
        if let traceStartedAt {
            GhosttyRuntimeTrace.flowEventIfActive(
                "tmux.windowSwipe",
                event: "ui.swipe.modelReturned",
                fields: [
                    "direction": "\(direction)",
                    "focused": "\(didFocus)",
                    "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: traceStartedAt),
                ]
            )
        }
        if !didFocus, traceStartedAt != nil {
            GhosttyRuntimeTrace.flowEndIfActive(
                "tmux.windowSwipe",
                event: "ui.swipe.rejected",
                fields: ["direction": "\(direction)"]
            )
        }
        inputCoordinator.handleSelectionChange(isInputAvailable: isTerminalInputAvailable)
    }

    func toggleKeyboardChrome() {
        let isInputAvailable = isTerminalInputAvailable
        GhosttyRuntimeTrace.flowBegin(
            "terminal.input",
            event: "ui.tap.keyboardToggle",
            fields: [
                "inputAvailable": "\(isInputAvailable)",
                "mode": "\(inputCoordinator.keyboardMode)",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let projection = GhosttyKeyboardToggleProjection(
            keyboardMode: inputCoordinator.keyboardMode,
            isInputAvailable: isInputAvailable
        )
        GhosttyRuntimeTrace.perf(
            "kbd.toggleKeyboard from=\(projection.previousMode.traceLabel) to=\(projection.expectedMode.traceLabel) inputAvailable=\(projection.isInputAvailable) startsSystemTransition=\(projection.startsSystemKeyboardTransition)"
        )

        performKeyboardChromeStateChange {
            keyboardViewportTransitionCoordinator.performKeyboardToggleTransition(
                projection: projection,
                beginTransition: { request in
                    _ = beginKeyboardViewportTransition(request)
                },
                applyKeyboardToggle: {
                    inputCoordinator.toggleKeyboard(
                        owner: .terminal,
                        isOwnerAvailable: projection.isInputAvailable
                    )
                    return inputCoordinator.keyboardMode
                },
                completeTransition: completeKeyboardViewportTransition
            )
        }
    }

    func refocusSystemKeyboardIfActive() {
        inputCoordinator.refocusSystemKeyboardIfActive(isInputAvailable: isTerminalInputAvailable)
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background {
            keyboardResponderHandoff.resolveTerminalComposition(for: .cancel)
        }
        if terminalCoverPhase.isRestoringKeyboard {
            guard phase == .active else { return }
            resumeTerminalCoverKeyboardRestorationIfPossible()
            return
        }

        guard !terminalCoverPhase.ownsTerminalInput else { return }
        let projection = GhosttySurfaceScreenLifecycleProjection(
            scenePhase: phase,
            isSelected: isSelected
        )

        guard projection.shouldRefocusSystemKeyboard else { return }
        refocusSystemKeyboardIfActive()
    }

    /// tmux only: a backend without the pane overview has no pinch.
    var pinchZoomHandler: ((Bool) -> Void)? {
        model.supportsPaneOverview ? { handlePinchZoom($0) } : nil
    }

    /// tmux only: a backend without the pane overview has no resize handles.
    var resizePaneHandler: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)? {
        model.supportsPaneOverview ? { _ = model.resizePane($0, axis: $1, cells: $2) } : nil
    }

    /// Without "Pinch to resize text", a pinch zooms the selected pane in, or out to every pane.
    private func handlePinchZoom(_ zoomIn: Bool) {
        guard model.pinchZoom(zoomIn) == .queued else { return }
        Haptic.tap()
    }
}
