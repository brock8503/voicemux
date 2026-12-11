import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// Where the screen's input goes: the focused pane's surface.
extension TmuxTerminalScreenAdapter {
    // MARK: Input routing

    private func preflightFocusedInput() -> FocusedTerminalInputSubmissionResult? {
        guard isTransportWritable else { return .transportUnavailable }
        guard focusedManagedSurface != nil else { return .noFocusedSurface }
        guard session?.presentation(for: effectiveFocusedPaneID) == .ready else { return .surfaceRejected }
        return nil
    }

    var holdsTmuxPrefixKey: Bool { true }

    var focusedInputSurfaceID: UUID? {
        guard preflightFocusedInput() == nil else { return nil }
        return focusedManagedSurface?.id
    }

    func sendInputToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return focusedManagedSurface?.sendInput(text) ?? .noFocusedSurface
    }

    func sendPasteToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return sendPaste(text, toPane: activeManagedPaneID)
    }

    func sendPaste(_ text: String, to surfaceID: UUID) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        return sendPaste(text, toPane: identities.paneID(for: surfaceID))
    }

    /// tmux does the pasting, since it knows whether the pane's program asked
    /// for bracketed paste. Like typing, a paste returns the pane's viewport
    /// to the bottom.
    private func sendPaste(
        _ text: String,
        toPane paneID: TmuxPaneID?
    ) -> FocusedTerminalInputSubmissionResult {
        guard let paneID, let controller, let managed = managedSurfacesByPaneID[paneID] else {
            return .noFocusedSurface
        }
        guard !text.isEmpty else { return .empty }
        guard managed.rendererIsAvailable else { return .surfaceRejected }
        _ = controller.sendPaste(paneID: paneID, text) { _ in }
        managed.scrollViewportToBottom()
        return .accepted
    }

    /// Types `text` into the pane `surfaceID` shows, as the keyboard types into the focused one. Only
    /// panes of the window on screen have a surface that takes input.
    func sendInput(_ text: String, to surfaceID: UUID) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        guard let managed = managedSurface(for: surfaceID) else { return .noFocusedSurface }
        return managed.sendInput(text)
    }

    func sendPasteAwaitingCommandCompletion(_ text: String, to surfaceID: UUID) async -> Bool {
        guard isTransportWritable,
              let managed = managedSurface(for: surfaceID)
        else { return false }
        return await managed.sendPasteAwaitingCommandCompletion(text)
    }

    func sendKeyEvent(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) -> FocusedTerminalInputSubmissionResult {
        guard isTransportWritable else { return .transportUnavailable }
        guard let managed = managedSurface(for: surfaceID) else { return .noFocusedSurface }
        return managed.sendKeyEvent(event)
    }

    func sendKeyEventAwaitingCommandCompletion(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) async -> Bool {
        guard isTransportWritable,
              let managed = managedSurface(for: surfaceID)
        else { return false }
        return await managed.sendKeyEventAwaitingCommandCompletion(event)
    }

    func sendKeyEventToFocusedSurface(_ event: GhosttySurfaceKeyEvent) -> FocusedTerminalInputSubmissionResult {
        if let preflight = preflightFocusedInput() { return preflight }
        return focusedManagedSurface?.sendKeyEvent(event) ?? .noFocusedSurface
    }

    func isMouseCaptured(for surfaceID: UUID) -> Bool {
        managedSurface(for: surfaceID)?.controlSurface.isMouseCaptured() ?? false
    }

    func sendMouseButton(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseButtonEvent
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        return managed.sendMouseButton(event) ? .sent : .surfaceRejected
    }

    func sendMousePosition(
        to surfaceID: UUID,
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        managed.sendMousePosition(position, mods: mods)
        return .sent
    }

    func sendMouseScroll(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseScrollEvent
    ) -> GhosttyMouseInputSubmissionOutcome {
        guard let managed = managedSurface(for: surfaceID) else {
            return .missingTarget(surfaceID)
        }
        managed.sendMouseScroll(event)
        return .sent
    }

    /// A tmux pane's history is in its local terminal, which reads the selection itself.
    func selectedText(in surfaceID: UUID, reportResult: Bool) async -> String? {
        managedSurface(for: surfaceID)?.controlSurface.readSelection()
    }

    /// A tmux pane's terminal knows where its lines wrap, so its link match is already whole.
    func completeLinkSelection(
        in surfaceID: UUID,
        at point: CGPoint,
        selected: GhosttyLongPressSelection
    ) async -> Bool {
        true
    }
}
