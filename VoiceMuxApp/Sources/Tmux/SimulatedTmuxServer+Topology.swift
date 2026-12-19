#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// How the simulated server's windows and panes change: new, selected, resized, split, joined and killed.
extension SimulatedTmuxServer {
    mutating func newWindow(named name: String?) -> String {
        let id = (windows.map(\.id).max() ?? 0) + 1
        let pane = (windows.flatMap(\.panes).max() ?? 0) + 1
        // As tmux does: the first number from `base-index` up that no window has, not one past the highest.
        var index = baseIndex
        while windows.contains(where: { $0.index == index }) { index += 1 }
        windows.append(Window(id: id, index: index, name: name ?? "zsh", panes: [pane]))
        windows.sort { $0.index < $1.index }
        // As tmux 3.8 tells it: the switch to the new window first, then the window.
        return select(id) + "%window-add @\(id)\n"
    }

    mutating func select(_ window: UInt64) -> String {
        guard windows.contains(where: { $0.id == window }) else { return "" }
        if window != activeWindow {
            lastWindows.removeAll { $0 == window }
            lastWindows.insert(activeWindow, at: 0)
        }
        activeWindow = window
        return "%session-window-changed $42 @\(window)\n"
    }

    mutating func selectPane(_ pane: UInt64, keepingZoom: Bool = false) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        // As tmux 3.8 does: selecting the window's active pane changes nothing, its zoom included.
        guard activePane(of: windows[index]) != pane else { return "" }
        let wasZoomed = isZoomed(windows[index])
        let changed = activePane(of: windows[index]) != pane
        // tmux 3.8 unzooms the window before it moves the zoom with -Z, and says so: the window's split layout
        // comes first, then the new pane, then the zoom on it, all in one write.
        var notifications = ""
        if wasZoomed, changed, keepingZoom {
            windows[index].zoomed = false
            notifications += layoutChange(windows[index])
            windows[index].zoomed = true
        }
        makeActive(pane, inWindowAt: index)
        if !keepingZoom { windows[index].zoomed = false }
        let window = windows[index]
        // As tmux does: the pane becomes its window's active pane, and no other window shows.
        notifications += "%window-pane-changed @\(window.id) %\(pane)\n"
        if wasZoomed, changed || !keepingZoom { notifications += layoutChange(window) }
        return notifications
    }

    /// `resize-pane -t T` unzooms T's window; `resize-pane -Z -t T` toggles its zoom, on T when T is a pane.
    /// `-L n` and `-R n` move the window's first border n cells (one without n), short of closing a pane; up and
    /// down leave side-by-side panes as they are. Stacked panes take up and down, and leave left and right.
    /// Any size or direction sends one `%layout-change`, and one more along the window's split, as in tmux.
    mutating func resizePane(_ words: [String]) -> String {
        let pane = target(words, "%")
        guard let index = windows.firstIndex(where: { window in
            pane.map { window.panes.contains($0) } ?? (target(words, "@") == window.id)
        }) else { return "" }
        let wasZoomed = isZoomed(windows[index])
        var notifications = ""
        if let pane, activePane(of: windows[index]) != pane {
            makeActive(pane, inWindowAt: index)
            notifications += "%window-pane-changed @\(windows[index].id) %\(pane)\n"
        }
        windows[index].zoomed = words.contains("-Z") ? !wasZoomed : false
        let moved = moveBorder(of: windows[index], words, pane: pane ?? activePane(of: windows[index]))
        let window = windows[index]
        // tmux 3.8 tells of any sizing once, and again along the window's split, even when no border moves.
        let along = window.panes.count > 1 ? (window.stacked ? ["-y", "-U", "-D"] : ["-x", "-L", "-R"]) : []
        if words.contains(where: ["-x", "-y", "-L", "-R", "-U", "-D"].contains) {
            let count = words.contains(where: along.contains) ? 2 : 1
            notifications += String(repeating: layoutChange(window), count: count)
        } else if moved || isZoomed(window) != wasZoomed || (wasZoomed && !notifications.isEmpty) {
            notifications += layoutChange(window)
        }
        return notifications
    }

    /// `split-window [-h|-v] [-b] [-t %pane]`: a new pane after the target, or before it with `-b`, the active pane
    /// of the window on screen without one, which becomes its window's active pane, as in tmux. A window's first
    /// split stacks its panes for `-v`, and sets them side by side otherwise; later ones keep that.
    mutating func split(_ words: [String]) -> String {
        let pane = target(words, "%") ?? windows.first { $0.id == activeWindow }.map(activePane(of:))
        guard let pane, let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        // tmux 3.8 halves the pane, and refuses one under 3 cells along the split: two of one cell and a border.
        let stacked = windows[index].panes.count == 1 ? words.contains("-v") : windows[index].stacked
        guard span(of: pane, in: windows[index], stacked: stacked) >= 3 else {
            refusal = "no space for a new pane"
            return ""
        }
        let new = (windows.flatMap(\.panes).max() ?? 0) + 1
        if windows[index].panes.count == 1 { windows[index].stacked = words.contains("-v") }
        let after = words.contains("-b") ? 0 : 1
        let position = windows[index].panes.firstIndex(of: pane).map { $0 + after } ?? windows[index].panes.count
        windows[index].panes.insert(new, at: position)
        makeActive(new, inWindowAt: index)
        return layoutChange(windows[index]) + "%window-pane-changed @\(windows[index].id) %\(new)\n"
    }

    /// `kill-pane`: the window's layout changes, then, if `pane` was active, the pane active before it takes over,
    /// else the one before it, else the one after, and tmux 3.8 says so. The window closes with its last pane.
    mutating func killPane(_ pane: UInt64) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        let id = windows[index].id
        let wasActive = activePane(of: windows[index]) == pane
        let position = windows[index].panes.firstIndex(of: pane) ?? 0
        windows[index].panes.removeAll { $0 == pane }
        paneTitles[pane] = nil
        lastPanes[id]?.removeAll { $0 == pane }
        let window = windows[index]
        guard !window.panes.isEmpty else { return killWindow(id) }
        guard wasActive else { return layoutChange(window) }
        let next = lastPanes[id]?.first(where: window.panes.contains) ?? window.panes[max(position - 1, 0)]
        lastPanes[id]?.removeAll { $0 == next }
        activePanes[id] = next
        return layoutChange(window) + "%window-pane-changed @\(id) %\(next)\n"
    }

    /// Makes `pane` its window's active pane, as tmux does, keeping the one it replaces first among the earlier ones.
    mutating func makeActive(_ pane: UInt64, inWindowAt index: Int) {
        let id = windows[index].id
        let previous = activePane(of: windows[index])
        var earlier = (lastPanes[id] ?? []).filter { $0 != pane && $0 != previous }
        if previous != pane { earlier.insert(previous, at: 0) }
        lastPanes[id] = earlier
        activePanes[id] = pane
    }

    /// `join-pane -d -s pane -t beside`: `pane` leaves its window, which closes if it was its last, and takes the
    /// place after `beside` in that pane's window, with a `%layout-change` for each window that changed.
    mutating func joinPane(_ pane: UInt64, beside: UInt64) -> String {
        guard pane != beside,
              let from = windows.firstIndex(where: { $0.panes.contains(pane) }),
              windows.contains(where: { $0.panes.contains(beside) })
        else { return "" }
        windows[from].panes.removeAll { $0 == pane }
        let source = windows[from]
        if activePanes[source.id] == pane { activePanes[source.id] = nil }
        guard let to = windows.firstIndex(where: { $0.panes.contains(beside) }),
              let position = windows[to].panes.firstIndex(of: beside)
        else { return "" }
        windows[to].panes.insert(pane, at: position + 1)
        let target = windows[to]
        if source.id == target.id { return layoutChange(target) }
        let left = source.panes.isEmpty ? killWindow(source.id) : layoutChange(source)
        return left + layoutChange(target)
    }

    mutating func killWindow(_ window: UInt64) -> String {
        guard windows.contains(where: { $0.id == window }) else { return "" }
        windows.removeAll { $0.id == window }
        // The session's last window: the session goes, and tmux 3.8 says only `%exit`, after the reply.
        guard !windows.isEmpty else {
            exited = true
            return ""
        }
        // Killing the client's own window: tmux 3.8 tells of the switch to the next window before the close.
        var notifications = ""
        if activeWindow == window, let next = windows.first { notifications = select(next.id) }
        lastWindows.removeAll { $0 == window }
        return notifications + "%window-close @\(window)\n"
    }
}
#endif
