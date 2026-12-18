import Foundation

extension TmuxPlace {
    /// Where `topology` is: its active window's active pane. Nil until tmux has said which.
    init?(serverID: UUID, topology: TmuxSessionController.TopologySnapshot) {
        guard let windowID = topology.activeWindowID,
              let paneID = topology.windows.first(where: { $0.id == windowID })?.activePaneID
        else { return nil }
        self.init(
            serverID: serverID,
            sessionName: topology.sessionName,
            windowID: Self.windowID(windowID),
            paneID: Self.paneID(paneID)
        )
    }

    /// The window the place is in, as History lists it: one row per window.
    var windowKey: String { Self.windowKey(serverID: serverID, sessionName: sessionName, windowID: windowID) }

    static func windowKey(serverID: UUID, sessionName: String, windowID: String) -> String {
        "\(serverID)|\(sessionName)|\(windowID)"
    }

    static func windowID(_ id: TmuxWindowID) -> String { "@\(id.rawValue)" }
    static func paneID(_ id: TmuxPaneID) -> String { "%\(id.rawValue)" }

    /// tmux's pane id from its "%5" form.
    static func tmuxPaneID(_ text: String) -> TmuxPaneID? {
        guard text.first == "%", let raw = UInt64(text.dropFirst()) else { return nil }
        return TmuxPaneID(raw)
    }

    /// tmux's window id from its "@3" form.
    static func tmuxWindowID(_ text: String) -> TmuxWindowID? {
        guard text.first == "@", let raw = UInt64(text.dropFirst()) else { return nil }
        return TmuxWindowID(raw)
    }

    /// The names and numbers of `topology`'s windows, by window key; a window's number is any of its panes'.
    static func labels(
        serverID: UUID,
        topology: TmuxSessionController.TopologySnapshot,
        paneIndexes: [TmuxPaneID: TmuxPaneIndex]
    ) -> [String: TmuxPlaceRecorder.Label] {
        var labels: [String: TmuxPlaceRecorder.Label] = [:]
        for window in topology.windows {
            let index = topology.panes.lazy
                .filter { $0.windowID == window.id }
                .compactMap { paneIndexes[$0.id]?.window }
                .first
            let key = windowKey(serverID: serverID, sessionName: topology.sessionName, windowID: windowID(window.id))
            labels[key] = TmuxPlaceRecorder.Label(name: window.name, index: index)
        }
        return labels
    }
}
