import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// Whether the terminal takes keys: from the keyboard to its pane, or, while it reconnects, into the
    /// held input.
    var isTerminalInputAvailable: Bool {
        isTerminalConnectedForInput || isHoldingInput
    }

    /// Whether input reaches the pane now, which a send needs.
    var isTerminalConnectedForInput: Bool {
        model.terminalInteractionProjection.isInputAvailable
    }

    /// Whether a reconnect that kept the last screen has drawn the new one: the point where the opening status
    /// would give way to the terminal, and the last screen to the new one.
    var isReconnectedScreenDrawn: Bool {
        reconnectCarryover.hasFrozenFrame && TerminalReadinessProjector.isTerminalStatusReady(
            model.terminalScreenPresentationProjection.readiness,
            commandFailureMessage: nil
        )
    }

    /// While the session reconnects with its last screen shown, keys go to the held input, never to the pane,
    /// until the new screen has drawn.
    var isHoldingInput: Bool {
        statusOverlayProjection(model.terminalScreenPresentationProjection.statusOverlay) == .reconnecting
    }

    /// A reconnect stopped for the user to act (`TerminalDisconnectReason.keepsLastScreen`) shows its last screen,
    /// dimmed, behind its card; it holds no input.
    var showsLastScreenBehindCard: Bool {
        reconnectCarryover.hasFrozenFrame && GhosttyTerminalPresentationProjector.showsLastScreenBehind(
            statusOverlayProjection(model.terminalScreenPresentationProjection.statusOverlay)
        )
    }

    /// Holds keyboard text typed while reconnecting. An armed modifier would make it a control key, so it is
    /// dropped along with the modifier.
    private func holdTerminalText(_ text: String) -> Bool {
        if !terminalInputController.armedModifiers.isEmpty {
            terminalInputController.clearModifiers()
            return true
        }
        reconnectCarryover.holdText(text)
        return true
    }

    /// Holds a key pressed while reconnecting as the bytes it would send: Backspace edits the held text, Return
    /// is dropped, and other keys are escape sequences the held input drops.
    private func holdTerminalKeyEvent(_ event: GhosttySurfaceKeyEvent) -> Bool {
        reconnectCarryover.holdKeyEvent(event)
        return true
    }

    var isTerminalViewportFrozen: Bool {
        terminalViewportCoordinator.isFrozen
    }

    func sendTerminalText(_ text: String, appliesModifiers: Bool = true) -> Bool {
        if isHoldingInput { return holdTerminalText(text) }
        return terminalInputController.performTextInput(
            text,
            holdsTmuxPrefix: model.holdsTmuxPrefixKey,
            keyTable: model.tmuxKeyTable,
            appliesModifiers: appliesModifiers,
            submit: submitTerminalText(_:),
            schedulePrefixFlush: scheduleTmuxPrefixInputFlush(token:),
            enterCopyMode: {
                let outcome = model.enterFocusedTmuxCopyMode()
                if outcome.isQueued {
                    GhosttyRuntimeTrace.flowEventIfActive(
                        "terminal.input",
                        event: "ui.tmuxPrefix.copyMode.queued"
                    )
                    return true
                }
                return false
            },
            runBinding: performTmuxBinding(_:)
        )
    }

    /// The key after tmux's prefix had `binding` in the server's prefix table: what `TmuxBindingAction` makes of it.
    private func performTmuxBinding(_ binding: TmuxKeyBinding) -> Bool {
        let action = TmuxBindingAction.plan(binding)
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.tmuxPrefix.binding",
            fields: ["action": action.traceLabel]
        )
        switch action {
        case .sendPrefix(let secondary):
            let prefixes = model.tmuxKeyTable?.prefixes ?? []
            let index = secondary ? 1 : 0
            if index < prefixes.count, let text = prefixes[index].inputText { return submitTerminalText(text) }
            return model.runTmuxBindingCommands([secondary ? "send-prefix -2" : "send-prefix"]).isQueued
        case .copyMode:
            return model.enterFocusedTmuxCopyMode().isQueued
        case .toggleZoom:
            return model.toggleFocusedPaneZoom().isQueued
        case .showSessions, .showWindows: openNavigationMenu(from: action == .showSessions ? .session : .window)
        case .confirmClosePane: bindingCloseRequest = model.focusedPaneCloseRequest()
        case .confirmCloseWindow: bindingCloseRequest = model.focusedWindowCloseRequest()
        // The app's own Home, never tmux's detach: the session stays on the server, as Home leaves it.
        case .goHome: navigationContext().goHome()
        case .run(let commands):
            return model.runTmuxBindingCommands(commands).isQueued
        case .refuse(let message):
            model.presentTmuxBindingRefusal(message)
        }
        return true
    }

    func performBindingClose(_ request: GhosttyBindingCloseRequest) {
        switch request.target {
        case .pane(let id, let topLevelID):
            closePaneFromNavigationMenu(id, topLevelID: topLevelID)
        case .topLevel(let id):
            closeTopLevelFromNavigationMenu(id)
        }
    }

    func submitTerminalText(_ outbound: String) -> Bool {
        let start = GhosttyRuntimeTrace.nowNanos()
        let submittedAt = GhosttyRuntimeTrace.latencyEnabled ? start : nil
        if let submittedAt {
            GhosttyRuntimeTrace.registerLatencyMarkers(
                in: outbound,
                label: "typed-input",
                submittedAt: submittedAt
            )
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.sendTerminalText.begin",
            fields: terminalInputTraceFields(
                extra: ["bytes": "\(outbound.lengthOfBytes(using: .utf8))"]
            ),
            at: submittedAt
        )
        let result = model.sendInputToFocusedSurface(outbound)
        GhosttyRuntimeTrace.typedInput(
            pane: model.focusedInputSurfaceID,
            bytes: outbound.lengthOfBytes(using: .utf8),
            accepted: result.isAccepted,
            "input.sendText bytes=\(outbound.lengthOfBytes(using: .utf8)) result=\(result) accepted=\(result.isAccepted) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.sendTerminalText.end",
            fields: terminalInputTraceFields(extra: [
                "accepted": "\(result.isAccepted)",
                "result": result.description,
            ])
        )
        if !result.isAccepted {
            GhosttyRuntimeTrace.flowEventIfActive(
                "terminal.input",
                event: "ui.sendTerminalText.rejected",
                fields: terminalInputTraceFields(extra: ["result": result.description])
            )
        }
        return result.isAccepted
    }

    private func scheduleTmuxPrefixInputFlush(token: UInt64) {
        Task { @MainActor in
            do {
                try await Task.sleep(for: Self.tmuxPrefixFlushDelay)
            } catch {
                return
            }

            flushPendingTmuxPrefixInputIfNeeded(matching: token)
        }
    }

    private func flushPendingTmuxPrefixInputIfNeeded() {
        guard let input = terminalInputController.flushPendingTmuxPrefixInput() else { return }
        _ = submitTerminalText(input)
    }

    private func flushPendingTmuxPrefixInputIfNeeded(matching token: UInt64) {
        guard let input = terminalInputController.flushPendingTmuxPrefixInput(matching: token) else { return }
        _ = submitTerminalText(input)
    }

    func sendTerminalPaste(_ text: String) -> Bool {
        if isHoldingInput { return holdTerminalText(text) }
        return terminalInputController.performPaste(
            text,
            submitPendingPrefix: submitTerminalText(_:),
            sendPaste: { model.sendPasteToFocusedSurface($0).isAccepted }
        )
    }

    func sendTerminalKeyEvent(_ event: GhosttySurfaceKeyEvent, appliesModifiers: Bool = true) -> Bool {
        if isHoldingInput { return holdTerminalKeyEvent(event) }
        return terminalInputController.performKeyEvent(
            event,
            appliesModifiers: appliesModifiers,
            keyTable: model.tmuxKeyTable,
            submitPendingPrefix: submitTerminalText(_:),
            sendKey: { event in
                let start = GhosttyRuntimeTrace.nowNanos()
                let result = model.sendKeyEventToFocusedSurface(event)
                GhosttyRuntimeTrace.perf(
                    "input.sendKey result=\(result) accepted=\(result.isAccepted) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
                )
                return result.isAccepted
            },
            runBinding: performTmuxBinding(_:)
        )
    }

    var sessionOpenFlowID: String {
        "session.open.\(presentation.workspaceID.uuidString)"
    }

    func terminalInputTraceFields(extra: [String: String] = [:]) -> [String: String] {
        let interactionProjection = model.terminalInteractionProjection
        var fields = [
            "activeLeaf": ghosttyDiagnosticShortID(interactionProjection.selectedActiveLeafID),
            "inputAvailable": "\(interactionProjection.isInputAvailable)",
            "keyboardMode": "\(inputCoordinator.keyboardMode)",
            "state": model.stateTraceLabel,
            "topLevels": "\(interactionProjection.windowCount)",
            "workspaceID": presentation.workspaceID.uuidString,
        ]
        for (key, value) in extra {
            fields[key] = value
        }
        return fields
    }

    static var tmuxPrefixFlushDelay: Duration { .milliseconds(750) }

    /// The screen's status, which a reconnect that kept the last screen says over the opening states, and an
    /// automatic try at an unreachable server leaves under its card.
    func statusOverlayProjection(
        _ overlay: GhosttyTerminalStatusOverlayProjection
    ) -> GhosttyTerminalStatusOverlayProjection {
        GhosttyTerminalPresentationProjector.retryingCardOverlay(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                overlay,
                sessionRuntimeState: presentation.runtimeState,
                hasPriorFrame: reconnectCarryover.hasFrozenFrame,
                isAwaitingAnchor: reconnectCarryover.isAwaitingAnchor || reconnectCarryover.isAwaitingFit
            ),
            retryingCard: reconnectCarryover.retryingCard
        )
    }
}
