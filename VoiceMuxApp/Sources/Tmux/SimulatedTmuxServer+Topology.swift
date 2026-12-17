#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// How the simulated server's windows and panes change: new, selected, resized, split, joined and killed.
extension SimulatedTmuxServer {
    mutating func newWindow(named name: String?) -> String {
        let id = (windows.map(\.id).max() ?? 0) + 1
        let pane = (windows.flatMap(\.panes).max() ?? 0) + 1
        let index = (windows.map(\.index).max() ?? -1) + 1
        windows.append(Window(id: id, index: index, name: name ?? "zsh", panes: [pane]))
        return "%window-add @\(id)\n" + select(id)
    }

    mutating func select(_ window: UInt64) -> String {
        guard windows.contains(where: { $0.id == window }) else { return "" }
        activeWindow = window
        return "%session-window-changed $42 @\(window)\n"
    }

    mutating func selectPane(_ pane: UInt64, keepingZoom: Bool = false) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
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
        activePanes[windows[index].id] = pane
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
    mutating func resizePane(_ words: [String]) -> String {
        let pane = target(words, "%")
        guard let index = windows.firstIndex(where: { window in
            pane.map { window.panes.contains($0) } ?? (target(words, "@") == window.id)
        }) else { return "" }
        let wasZoomed = isZoomed(windows[index])
        var notifications = ""
        if let pane, activePane(of: windows[index]) != pane {
            activePanes[windows[index].id] = pane
            notifications += "%window-pane-changed @\(windows[index].id) %\(pane)\n"
        }
        windows[index].zoomed = words.contains("-Z") ? !wasZoomed : false
        let moved = moveBorder(of: windows[index], words)
        if moved || isZoomed(windows[index]) != wasZoomed || (wasZoomed && !notifications.isEmpty) {
            notifications += layoutChange(windows[index])
        }
        return notifications
    }

    /// `split-window [-h|-v] [-b] [-t %pane]`: a new pane after the target, or before it with `-b`, the active pane
    /// of the window on screen without one, which becomes its window's active pane, as in tmux. A window's first
    /// split stacks its panes for `-v`, and sets them side by side otherwise; later ones keep that.
    mutating func split(_ words: [String]) -> String {
        let pane = target(words, "%") ?? windows.first { $0.id == activeWindow }.map(activePane(of:))
        guard let pane, let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        let new = (windows.flatMap(\.panes).max() ?? 0) + 1
        if windows[index].panes.count == 1 { windows[index].stacked = words.contains("-v") }
        let after = words.contains("-b") ? 0 : 1
        let position = windows[index].panes.firstIndex(of: pane).map { $0 + after } ?? windows[index].panes.count
        windows[index].panes.insert(new, at: position)
        activePanes[windows[index].id] = new
        return layoutChange(windows[index]) + "%window-pane-changed @\(windows[index].id) %\(new)\n"
    }

    mutating func killPane(_ pane: UInt64) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        windows[index].panes.removeAll { $0 == pane }
        paneTitles[pane] = nil
        let window = windows[index]
        if activePanes[window.id] == pane { activePanes[window.id] = nil }
        guard window.panes.isEmpty else { return layoutChange(window) }
        return killWindow(window.id)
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
        var notifications = "%window-close @\(window)\n"
        if activeWindow == window, let next = windows.first { notifications += select(next.id) }
        return notifications
    }
}
#endif
