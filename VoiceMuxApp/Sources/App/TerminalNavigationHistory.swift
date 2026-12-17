import Foundation

/// A place the user has been: one tmux window, as the History menu lists it. tmux-side switches count too.
struct TerminalNavigationHistoryEntry: Identifiable, Equatable {
    /// The window's own id in its session on its server, so a place visited twice is one entry.
    let id: String
    let serverID: SavedServer.ID
    /// How its session opens again.
    let route: TerminalNavigationSession.Route
    let sessionName: String
    /// tmux's id for the window ("@3"), which a rename or a renumber keeps.
    let tmuxWindowID: String
    /// The pane last active in it, which going back makes active again; nil when not known.
    var lastPaneID: String?
    /// The window's number in tmux when last seen.
    var index: Int?
    var windowName: String
    let lastSeen: Date
    /// Its session is open on this phone. A place on a server that isn't is dimmed, and going there reconnects.
    var isConnected = true
    /// Its panes' agents, while its session is open.
    var agentStates: [TerminalPaneAgentState] = []
}

/// What the History menu offers: the places, going back to one, its actions, and Flip.
struct TerminalNavigationHistory {
    /// How many places the menu lists.
    static let limit = 5

    var entries: [TerminalNavigationHistoryEntry] = []
    /// Goes to a place in another session, connecting to it first when it isn't open.
    var open: (TerminalNavigationHistoryEntry) -> Void = { _ in }
    /// Goes to a place in another session, then opens its window's actions there.
    var edit: (TerminalNavigationHistoryEntry) -> Void = { _ in }
    /// Goes back to the place before this one; nil when there is none.
    var flip: (() -> Void)?

    /// Where the navigation button opens the menu: History once a place is recorded, the windows until then.
    var buttonLevel: TerminalNavigationMenuLevel { entries.isEmpty ? .windows : .history }

    /// One row of the menu: a place, and when it is in the session on screen, its window there.
    struct Row: Identifiable, Equatable {
        let entry: TerminalNavigationHistoryEntry
        /// The live window, whose name, number and agents the row shows and whose actions Edit opens in place.
        let window: TerminalNavigationWindow?

        var id: String { entry.id }
        var title: String { window?.name ?? entry.windowName }
        var index: Int? { window?.index ?? entry.index }
        var sessionName: String { entry.sessionName }
    }

    /// The menu's rows from `entries`: newest first, each place once, at most `limit`. Places in the session on
    /// screen (`sessionName` on `serverID`) are matched to its `windows` by number; the window on screen, and any
    /// window gone from that session, are left out. By number until the windows carry tmux's id, which a renumber
    /// keeps: then by `tmuxWindowID`.
    static func rows(
        _ entries: [TerminalNavigationHistoryEntry],
        serverID: SavedServer.ID?,
        sessionName: String,
        windows: [TerminalNavigationWindow]
    ) -> [Row] {
        let current = windows.first(where: \.isCurrent)?.id
        var seen = Set<String>()
        let rows = entries.sorted { $0.lastSeen > $1.lastSeen }.compactMap { entry -> Row? in
            guard seen.insert(entry.id).inserted else { return nil }
            guard entry.serverID == serverID, entry.sessionName == sessionName else {
                return Row(entry: entry, window: nil)
            }
            guard let window = windows.first(where: { $0.index != nil && $0.index == entry.index }),
                  window.id != current
            else { return nil }
            return Row(entry: entry, window: window)
        }
        return Array(rows.prefix(limit))
    }
}
