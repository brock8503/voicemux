import Foundation

extension ShellHistoryCache {
    /// How long `follow` waits, as it starts on a pane, before reading the pane's history again when what was read is
    /// stale. A pane switch starts it, and the switch's recapture is still on the link then.
    static let followStartDelay: Duration = .seconds(1)

    /// Whether `follow` goes on with `pane`. A pane with a history read already keeps showing it for `startDelay`
    /// first, so a stale one's read (a tmux lookup and an SSH exec) doesn't share the link with a pane switch's
    /// recapture. A pane with nothing read yet goes on at once, so its key can show. False when the follow was
    /// cancelled during the wait (switched away again): nothing is read for it.
    func waitedToFollow(_ pane: TmuxPaneID, startDelay: Duration) async -> Bool {
        guard case .loaded = state(for: pane) else { return true }
        try? await Task.sleep(for: startDelay)
        return !Task.isCancelled
    }
}
