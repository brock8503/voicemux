#if DEBUG
import Foundation

extension TerminalNavigationHistory {
    /// A place as UI tests give it: `{"index": 1, "name": "logs", "session": "api", "stale": true, "agents": ["1"]}`.
    /// With no "session" it is in the session on screen; "agents" are tmux's values, "0" idle, "1" working and
    /// "2" needs attention.
    private struct Place: Decodable {
        let index: Int
        let name: String
        var session: String?
        var stale: Bool?
        var agents: [String]?
    }

    /// The places UI tests set in `VOICEMUX_UI_TEST_HISTORY`, a JSON array of them, newest first, until tmux keeps
    /// the real ones. Going to or editing a place in another session, and Flip, do nothing. Nil without the setting.
    static func uiTestStub(
        serverID: SavedServer.ID?,
        sessionName: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TerminalNavigationHistory? {
        guard let json = environment["VOICEMUX_UI_TEST_HISTORY"], let serverID,
              let places = try? JSONDecoder().decode([Place].self, from: Data(json.utf8))
        else { return nil }
        let now = Date()
        let entries = places.enumerated().map { offset, place in
            let session = place.session ?? sessionName ?? ""
            return TerminalNavigationHistoryEntry(
                id: "\(serverID)|\(session)|@\(place.index)",
                serverID: serverID,
                route: .recent(UUID()),
                sessionName: session,
                tmuxWindowID: "@\(place.index)",
                index: place.index,
                windowName: place.name,
                lastSeen: now.addingTimeInterval(-Double(offset) * 60),
                isConnected: place.stale != true,
                agentStates: (place.agents ?? []).compactMap { TerminalPaneAgentState(tmuxValue: $0) }
            )
        }
        return TerminalNavigationHistory(entries: entries, flip: {})
    }
}
#endif
