#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's view of its client: the size it sends, the options it reads, the panes it pauses.
extension SimulatedTmuxServer {
    /// Every window to the size the client last sent, which `clientSizeHold` held back until now, with the
    /// `%layout-change` tmux sends for each. Nothing is printed again: the panes' programs draw nothing for it.
    mutating func takeClientSize() -> String {
        clientSizeHold = nil
        guard let clientSize else { return "" }
        let width = max(clientSize.columns, wideClientColumns ?? 0)
        guard width != columns || clientSize.rows != rows else { return "" }
        columns = width
        rows = clientSize.rows
        resizes += 1
        return windows.map(layoutChange).joined()
    }

    /// Every window to `columns` wide, with the `%layout-change` tmux sends for each.
    mutating func resizeWindows(to columns: Int) -> String {
        self.columns = columns
        return windows.map(layoutChange).joined()
    }

    /// `refresh-client -C WxH` (or tmux 2's `W,H`): the client's new size, which every window takes when the
    /// server follows it, with a `%layout-change` for each. A wider second client keeps the windows at least its
    /// width. A size the windows already have changes nothing, as in tmux.
    mutating func resizeClient(_ words: [String]) -> String {
        guard let flag = words.firstIndex(of: "-C"), flag + 1 < words.count else { return "" }
        let size = words[flag + 1].split(whereSeparator: { $0 == "x" || $0 == "," }).compactMap { Int($0) }
        guard size.count == 2, size[0] > 0, size[1] > 0 else { return "" }
        clientSize = (size[0], size[1])
        let width = max(size[0], wideClientColumns ?? 0)
        guard followsClientSize, clientSizeHold != .whole else { return "" }
        let height = clientSizeHold == .rows ? rows : size[1]
        guard width != columns || height != rows else { return "" }
        columns = width
        rows = height
        resizes += 1
        return windows.map(layoutChange).joined()
    }

    /// `options` as `show-options -g` lists them, each value quoted as tmux quotes one with spaces.
    var optionLines: String {
        options.sorted { $0.key < $1.key }.map { name, value in
            let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\(name) \"\(escaped)\"\n"
        }.joined()
    }

    /// `refresh-client -A '%<pane>:pause'` or `':continue'`, which a client sends around a recapture: tmux pauses the
    /// pane, saying `%pause` after the command's reply (a notification never comes inside one; tmux 3.8 checked), and
    /// sends nothing of it until the continue, which it answers with `%continue` the same way. Any other `-A` request
    /// changes nothing.
    mutating func pauseOrContinue(_ words: [String]) -> String {
        guard let flag = words.firstIndex(of: "-A"), flag + 1 < words.count else { return "" }
        let request = unquoted(words[flag + 1]).split(separator: ":")
        guard request.count == 2, request[0].first == "%", let pane = UInt64(request[0].dropFirst()) else { return "" }
        switch request[1] {
        case "pause":
            clientPausedPanes.insert(pane)
            return "%pause %\(pane)\n"
        case "continue":
            clientPausedPanes.remove(pane)
            return "%continue %\(pane)\n"
        default:
            return ""
        }
    }
}
#endif
