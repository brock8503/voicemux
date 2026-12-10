import Combine
import CoreGraphics
import Foundation
import GhosttyKit

/// The session behind the screen, its prefix-table bindings and its agents' highlights, and what the screen
/// says of tmux's detach and close reasons.
extension TmuxTerminalScreenAdapter {
    // MARK: The session

    /// Renames the session from the menu's Rename, and returns the name tmux read back: tmux turns `.` and `:` into `_`.
    func renameSession(to name: String) async -> String? {
        guard let controller else { return nil }
        do {
            return try await controller.renameSession(to: name)
        } catch {
            sessionActionFailed(error, event: "menu.renameSession.failed", label: "rename the session")
            return nil
        }
    }

    /// How many other clients share this session, for the menu's Detach Others. The grid asks each time it opens,
    /// so a failure leaves Detach Others off without a notice, and is logged once for the session.
    func otherClientCount() async -> Int? {
        guard let controller else { return nil }
        do {
            return try await controller.otherClientNames().count
        } catch {
            if !hasLoggedOtherClientsFailure {
                hasLoggedOtherClientsFailure = true
                let nsError = error as NSError
                VoiceMuxLog.error(.tmux, "menu.otherClients.failed", ["domain": nsError.domain, "code": nsError.code])
            }
            return nil
        }
    }

    /// Detaches this session's other clients by name, one by one: `detach-client -a` would detach every client
    /// of the server, this phone's other sessions too.
    func detachOtherClients() async {
        guard let controller else { return }
        do {
            let names = try await controller.otherClientNames()
            if let error = await Self.detachEach(names, detach: { try await controller.detachClient(named: $0) }) {
                throw error
            }
        } catch {
            sessionActionFailed(error, event: "menu.detachOthers.failed", label: "detach the other clients")
        }
    }

    /// Detaches each of `names`, going on past one that fails, as a client can detach by itself between the list and
    /// its turn; the first failure, if any, to report once.
    static func detachEach(_ names: [String], detach: (String) async throws -> Void) async -> (any Error)? {
        var firstError: (any Error)?
        for name in names {
            do {
                try await detach(name)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        return firstError
    }

    /// Kills the session on screen, from the menu's Close, by its id, which a rename doesn't change. True once it
    /// is gone, so its terminal closes; false, with a notice, while it lives on, so the terminal stays.
    func closeSession() async -> Bool {
        guard let controller else { return false }
        do {
            try await controller.killCurrentSession()
            return true
        } catch {
            guard !Self.sessionIsGone(after: error) else { return true }
            sessionActionFailed(error, event: "menu.closeSession.failed", label: "close the session")
            return false
        }
    }

    /// Whether a kill that threw `error` killed the session all the same: tmux closes this client before it replies,
    /// which `run` reports as `.sessionUnavailable`.
    nonisolated static func sessionIsGone(after error: any Error) -> Bool {
        (error as? TmuxCommandError) == .sessionUnavailable
    }

    /// Logs a session action's failure by its error's domain and code alone, and tells the user. `label` says what
    /// the action was, after "Couldn’t".
    private func sessionActionFailed(_ error: any Error, event: StaticString, label: String) {
        let nsError = error as NSError
        VoiceMuxLog.error(.tmux, event, ["domain": nsError.domain, "code": nsError.code])
        commandFailure.presentFailure("Couldn’t \(label)")
    }

    /// Titles a tmux pane (`select-pane -T`), from the menu's Rename, and reads the titles again so the menu shows it.
    /// A name tmux would refuse, or a pane gone, sends nothing.
    func renamePane(_ id: UUID, to name: String) -> Bool {
        guard let paneID = identities.paneID(for: id),
              latestTopology?.panes.contains(where: { $0.id == paneID }) == true,
              let controller,
              controller.requestRenamePane(paneID: paneID, name: name)
        else { return false }
        refreshPaneTitles()
        return true
    }

    func enterFocusedTmuxCopyMode() -> GhosttyTerminalActionOutcome {
        guard let controller, let activeManagedPaneID else {
            return .missingTarget(.focusedPane)
        }
        controller.requestCopyMode(paneID: activeManagedPaneID)
        return .queued
    }

    // MARK: Prefix-table bindings

    /// Runs a binding's commands in order over the control channel, the first aimed at the focused pane
    /// (`TmuxBindingAction.targeted`). A command tmux refuses stops the rest, as in tmux, and is shown and logged by
    /// its error alone.
    func runTmuxBindingCommands(_ commands: [String]) -> GhosttyTerminalActionOutcome {
        guard let controller else { return .missingTarget(.focusedPane) }
        let aimed = TmuxBindingAction.targeted(commands, at: activeManagedPaneID)
        Task { @MainActor [weak self] in
            for command in aimed {
                do {
                    _ = try await controller.run(command)
                } catch {
                    guard !(error is CancellationError) else { return }
                    VoiceMuxLog.error(.tmux, "tmuxKeys.bindingFailed", ["commands": aimed.count], error: error)
                    self?.commandFailure.presentFailure("Couldn’t run that key’s command")
                    return
                }
            }
        }
        return .queued
    }

    func presentTmuxBindingRefusal(_ message: String) {
        commandFailure.presentFailure(message)
    }

    /// `resize-pane -Z`: zooms the focused pane in, or its window out when it is zoomed.
    func toggleFocusedPaneZoom() -> GhosttyTerminalActionOutcome {
        let zoomed = latestTopology.flatMap { topology in
            topology.windows.first { $0.id == topology.activeWindowID }?.zoomed
        } ?? false
        return setFocusedPaneZoomed(!zoomed)
    }

    /// The focused pane and its window, with the confirmation the menu shows before closing it.
    func focusedPaneCloseRequest() -> GhosttyBindingCloseRequest? {
        guard let paneSurface = activeManagedSurface?.id,
              let windowSurface = topologySnapshot.selectedTopLevelID
        else { return nil }
        let pane = paneSelectionSheetRenderProjection(topLevelID: windowSurface).panes.first { $0.id == paneSurface }
        guard let confirmation = pane?.closeConfirmation else { return nil }
        return GhosttyBindingCloseRequest(target: .pane(paneSurface, topLevelID: windowSurface), confirmation: confirmation)
    }

    /// The window on screen, with the confirmation the menu shows before closing it.
    func focusedWindowCloseRequest() -> GhosttyBindingCloseRequest? {
        guard let windowSurface = topologySnapshot.selectedTopLevelID,
              let confirmation = windowSelectionSheetRenderProjection().windows
                  .first(where: { $0.id == windowSurface })?.closeConfirmation
        else { return nil }
        return GhosttyBindingCloseRequest(target: .topLevel(windowSurface), confirmation: confirmation)
    }
}

extension TmuxTerminalScreenAdapter {
    /// A pane on screen by its surface; a pane or window elsewhere in the session as `.otherWindow`.
    func agentHighlightRegion(for target: AgentApprovalTarget) -> AgentHighlightRegion? {
        guard let topology = latestTopology else { return nil }
        switch target {
        case .pane(let id):
            guard let raw = Self.agentID(id, prefix: "%"),
                  let pane = topology.panes.first(where: { $0.id == TmuxPaneID(raw) })
            else { return nil }
            if pane.windowID == topology.activeWindowID, let surface = surfaceID(forPane: pane.id),
               terminalViewportPresentationProjection.panes.contains(where: { $0.id == surface && $0.visibleFrame != nil }) {
                return .pane(surface)
            }
            return .otherWindow
        case .window(let id):
            guard let raw = Self.agentID(id, prefix: "@"),
                  topology.windows.contains(where: { $0.id == TmuxWindowID(raw) })
            else { return nil }
            return TmuxWindowID(raw) == topology.activeWindowID ? .shownWindow : .otherWindow
        }
    }

    /// The number in an agent's `%3` or `@3`.
    private static func agentID(_ id: String, prefix: Character) -> UInt64? {
        guard id.first == prefix else { return nil }
        return UInt64(id.dropFirst())
    }
}

// MARK: - Shared reason mapping

extension TmuxSessionController.DetachReason {
    var terminalDisconnectReason: TerminalDisconnectReason {
        switch self {
        // tmux ends the client whether the session ended or another client detached this one; reconnecting
        // attaches if the session is still there and finds out if it isn't.
        case .serverExited(let reason):
            TerminalDisconnectReason(kind: .transportIO, message: reason ?? "tmux ended the client")
        case .transportClosed:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "connection lost"
            )
        case .keepaliveTimeout:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "the server stopped answering",
                closedByKeepalive: true
            )
        case .pathChanged:
            TerminalDisconnectReason(
                kind: .transportIO,
                message: "the network changed and the server stopped answering",
                closedForPathChange: true
            )
        case .channelAborted:
            TerminalDisconnectReason(
                kind: .runtime,
                message: "tmux control protocol error"
            )
        case .outOfMemory:
            TerminalDisconnectReason(
                kind: .runtime,
                message: "tmux session sync failed"
            )
        case .sessionEnded:
            TerminalDisconnectReason(kind: .sessionEnded, message: "tmux has no session by this name")
        }
    }
}

extension TmuxSessionController.CloseReason {
    var terminalDisconnectReason: TerminalDisconnectReason {
        switch self {
        case .unsupportedVersion(let version):
            BackendProblem.unsupportedVersion(version).disconnectReason(for: .tmux)
        }
    }
}

extension TmuxTerminalScreenAdapter {
    /// What the request was, in words, after "Couldn’t".
    nonisolated static func failurePhrase(for request: TmuxSessionController.Request) -> String {
        failurePhrases[request] ?? "run that tmux command"
    }

    nonisolated private static let failurePhrases: [TmuxSessionController.Request: String] = [
        .newWindow: "open a new window", .renameWindow: "rename the window", .splitPane: "split the pane",
        .closePane: "close the pane", .closeWindow: "close the window", .selectWindow: "switch windows",
        .selectPane: "switch panes", .zoomPane: "zoom the pane", .resizePane: "resize the pane",
        .copyMode: "scroll back", .setClientSize: "resize the session", .sendInput: "send the input",
        .joinPane: "move the pane", .moveWindow: "move the window", .swapWindow: "swap the windows",
        .selectLayout: "change the layout", .renamePane: "rename the pane"
    ]
}
