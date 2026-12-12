import Foundation

// `list_links` and `open_link`: a printed link opened in the preview drawer as a tap opens it.
extension VoiceMuxAppControl: AgentLinking {
    func listLinks(pane: String?) async throws -> [AgentLinks.Link] {
        let tmux = try requireTerminal().backend.tmux
        let links = try await links(in: try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux), tmux)
        VoiceMuxLog.info(.agent, "tool.listLinks", ["count": links.count])
        return links
    }

    func openLink(_ spec: String?, pane: String?) async throws -> AgentLinks.Link {
        let tmux = try requireTerminal().backend.tmux
        let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
        let pick = AgentLinks.pick(spec, from: try await links(in: paneID, tmux))
        guard case .link(let link) = pick else { throw AgentLinks.failure(for: pick, spec: spec) }
        let surfaceID = try tmuxInputSurface(Self.paneID(paneID), tmux)
        guard let open = TerminalPreviewOpeners.opener(for: tmux.model), open(surfaceID, link.candidate) else {
            throw AgentControlError.failed("This terminal can't open a preview.")
        }
        // The agent steps down to the pill so the preview drawer shows.
        if let agent = model?.agent, agent.presentation == .expanded || agent.presentation == .voice {
            agent.presentation = .docked
        }
        VoiceMuxLog.info(.agent, "tool.openLink", ["kind": link.kind.rawValue])
        return link
    }

    private func links(in paneID: TmuxPaneID, _ tmux: TmuxTerminal) async throws -> [AgentLinks.Link] {
        let capture = try await capture(paneID, lines: AgentLinks.captureLines, in: tmux.session, whileRunning: false)
        return AgentLinks.links(in: capture.text)
    }
}
