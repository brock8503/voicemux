#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// libghostty's `remux-size` subscription, answered as tmux 3.8 does: once a client subscribes, after each command's
// reply, a `%subscription-changed` line for every pane whose size isn't the one last sent, so every pane's at first.
// A change with no `%layout-change`, such as a `pane-border-status` line set while attached, sends one too.
extension SimulatedTmuxServer {
    static let paneSizeSubscription = "remux-size"

    /// `refresh-client -f pause-after=<s> -B 'remux-size:%*:#{pane_id} #{pane_width} #{pane_height}'`, which
    /// GhosttyKit sends as it attaches: the subscription, and the pause age with it.
    mutating func subscribeToPaneSizes(_ command: Command) -> Reply? {
        let words = command.words
        guard let flag = words.firstIndex(of: "-B"), flag + 1 < words.count,
              words[flag + 1].hasPrefix("'\(Self.paneSizeSubscription):") else { return nil }
        sentPaneSizes = [:]
        return refreshClientFlags(command) ?? ("", "")
    }

    /// `set-option -g pane-border-status top|bottom|off`: the line tmux takes a row of the panes on the window's
    /// edge for. Other global options keep their launch values.
    mutating func setPaneBorderStatus(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count == 4, words[1] == "-g", words[2] == "pane-border-status" else { return nil }
        options[words[2]] = unquoted(words[3])
        return ("", "")
    }

    /// The subscription's lines for the panes whose size changed since it last sent theirs, in window order.
    mutating func paneSizeChanges() -> String {
        guard let sent = sentPaneSizes else { return "" }
        let widths = paneWidths, heights = paneHeights
        var now: [UInt64: String] = [:]
        var lines = ""
        for window in windows {
            for pane in window.panes {
                let size = "%\(pane) \(widths[pane] ?? columns) \(heights[pane] ?? rows)"
                now[pane] = size
                guard sent[pane] != size else { continue }
                lines += "%subscription-changed \(Self.paneSizeSubscription) $42 @\(window.id) \(window.index) "
                    + "%\(pane) : \(size)\n"
            }
        }
        sentPaneSizes = now
        return lines
    }
}
#endif
