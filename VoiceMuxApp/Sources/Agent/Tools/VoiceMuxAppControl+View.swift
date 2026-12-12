import Foundation

// What the agent changes in the user's view of the terminal: `scroll_terminal` moves a pane's viewport as the user's
// own scroll would. Nothing here reaches the server, so nothing waits for approval.
extension VoiceMuxAppControl: AgentScrolling {
    func scrollTerminal(_ request: AgentScroll.Request) async throws -> AgentScroll.Result {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try request.pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            let surfaceID = try tmuxInputSurface(Self.paneID(paneID), tmux)
            guard let surface = tmux.adapter.terminalManagedSurfaceLookup.managedSurface(for: surfaceID) else {
                throw AgentControlError.failed(
                    "Pane \(Self.paneID(paneID)) isn't on screen yet. Try again in a moment."
                )
            }
            guard surface.scrollsItsViewport else { throw Self.scrollsWithItsOwnKeys(paneID) }
            // The rows on screen; tmux's height counts the tall grid, about twice that.
            let paneRows = surface.shownRowsForAgent
                ?? tmux.topology.panes.first { $0.id == paneID }.map { Int($0.height) / 2 } ?? 24
            let pageRows = AgentScroll.pageRows(paneRows: paneRows)
            var target = AgentScroll.target(
                from: surface.rowsAboveBottomForAgent, direction: request.direction, pages: request.pages,
                pageRows: pageRows
            )
            var foundLine: String?
            if let text = request.find {
                let rows = try await screenRows(paneID, tmux)
                guard let found = AgentScroll.find(text, in: rows, pageRows: pageRows) else {
                    throw AgentControlError.failed("No line in the pane's recent output contains that text.")
                }
                target = found.rowsAboveBottom
                foundLine = found.line
            }
            // A full-screen app may have started while the find read the pane.
            guard surface.scrollViewport(toRowsAboveBottom: target) else { throw Self.scrollsWithItsOwnKeys(paneID) }
            VoiceMuxLog.info(.agent, "tool.scroll", [
                "direction": request.find == nil ? request.direction.rawValue : "find",
                "pages": request.pages, "atBottom": surface.rowsAboveBottomForAgent == 0
            ])
            return AgentScroll.Result(
                pane: Self.paneID(paneID), rowsAboveBottom: surface.rowsAboveBottomForAgent, foundLine: foundLine
            )
        }
    }

    private static func scrollsWithItsOwnKeys(_ paneID: TmuxPaneID) -> AgentControlError {
        .failed(
            "Pane \(Self.paneID(paneID)) shows a full-screen app, which scrolls with its own keys. "
                + "Use send_keys (PageUp, PageDown) instead."
        )
    }

    /// The pane's rows for the find (`AgentScroll.screenRows`), its errors told as `read_pane` tells them.
    private func screenRows(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async throws -> [String] {
        let pane = Self.paneID(paneID)
        let lines = TmuxPaneCapture.lineRange.upperBound
        do {
            let size = try await tmux.session.runTmuxCommand(AgentScroll.sizeCommand(pane: pane))
            let capture = try await tmux.session.runTmuxCommand(AgentScroll.captureCommand(pane: pane, lines: lines))
            // A pane closed while the find read it.
            guard try requireTerminal().backend.tmux.topology.panes.contains(where: { $0.id == paneID }) else {
                throw TmuxCommandError.paneUnavailable
            }
            return AgentScroll.screenRows(capture: capture, size: size, lines: lines)
        } catch TmuxCommandError.paneUnavailable {
            throw AgentControlError.failed("Pane \(pane) is no longer in the session.")
        } catch let error as TmuxCommandError {
            VoiceMuxLog.error(.agent, "tool.scroll.readFailed", ["error": Self.logKind(error)])
            throw AgentControlError.failed(error.errorDescription ?? "Couldn't read the pane.")
        }
    }

    /// The error's case alone: tmux's own words, which may name a pane's content or a path, stay out of the log.
    private static func logKind(_ error: TmuxCommandError) -> String {
        switch error {
        case .sessionUnavailable: "sessionUnavailable"
        case .connectionLost: "connectionLost"
        case .paneUnavailable: "paneUnavailable"
        case .invalidCommand: "invalidCommand"
        case .commandFailed: "commandFailed"
        case .commandUnanswered: "commandUnanswered"
        }
    }
}
