import Foundation

/// The command that reads every pane's title, app, numbers and agent state, and what its reply says of each pane.
extension TmuxTerminalScreenAdapter {
    /// Asks each pane in the session for its id, agent state, app and title. The app is `appFormat`, else the
    /// pane's foreground command; a format with a single quote can't be quoted into the command, so it is
    /// ignored.
    nonisolated static func paneTitlesCommand(appFormat: String?) -> String {
        let app = TmuxPaneAppMonitor.format(appFormat)
        return "list-panes -s -F '#{pane_id} #{window_index} #{pane_index}\t#{@agent_active}\t\(app)\t#{pane_title}'"
    }

    nonisolated static let paneTitlesCommand = paneTitlesCommand(appFormat: nil)

    /// One pane's line of a `paneTitlesCommand` reply.
    private struct PaneLine {
        let paneID: TmuxPaneID
        let index: TmuxPaneIndex?
        let agentState: Substring
        let app: Substring
        let title: Substring
    }

    /// `%12 window pane<tab>agent state<tab>app<tab>name` lines from `paneTitlesCommand`; the two numbers may be
    /// missing, and the name may hold tabs.
    nonisolated private static func paneLines(_ reply: String) -> [PaneLine] {
        reply.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            let head = parts[0].split(separator: " ")
            guard let first = head.first, first.hasPrefix("%"), let raw = UInt64(first.dropFirst()) else { return nil }
            let index = head.count == 3
                ? Int(head[1]).flatMap { window in Int(head[2]).map { TmuxPaneIndex(window: window, pane: $0) } }
                : nil
            return PaneLine(
                paneID: TmuxPaneID(rawValue: raw), index: index, agentState: parts[1], app: parts[2], title: parts[3]
            )
        }
    }

    /// The window and pane number of each pane the reply numbers.
    nonisolated static func parsePaneIndexes(_ reply: String) -> [TmuxPaneID: TmuxPaneIndex] {
        Dictionary(
            paneLines(reply).compactMap { line in line.index.map { (line.paneID, $0) } },
            uniquingKeysWith: { $1 }
        )
    }

    nonisolated static func parsePaneTitles(_ reply: String) -> [TmuxPaneID: String] {
        Dictionary(paneLines(reply).map { ($0.paneID, String($0.title)) }, uniquingKeysWith: { $1 })
    }

    /// Panes whose app is not blank, lowercased and trimmed.
    nonisolated static func parsePaneApps(_ reply: String) -> [TmuxPaneID: String] {
        Dictionary(
            paneLines(reply).compactMap { line in
                let value = line.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.isEmpty ? nil : (line.paneID, value)
            },
            uniquingKeysWith: { $1 }
        )
    }

    /// Panes whose agent state is set; a pane without an agent has none.
    nonisolated static func parsePaneAgentStates(_ reply: String) -> [TmuxPaneID: TerminalPaneAgentState] {
        Dictionary(
            paneLines(reply).compactMap { line in
                TerminalPaneAgentState(tmuxValue: line.agentState).map { (line.paneID, $0) }
            },
            uniquingKeysWith: { $1 }
        )
    }
}
