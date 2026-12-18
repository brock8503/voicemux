#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's answers to the commands that change it: its sessions and clients, options and
// environment, windows and panes.
extension SimulatedTmuxServer {
    // MARK: Sessions and clients

    mutating func renameSession(_ command: Command) -> Reply? {
        if let name = name(in: command.text) { sessionName = name }
        return ("", "")
    }

    mutating func detachClient(_ command: Command) -> Reply? {
        if let name = name(in: command.text) { otherClientNames.removeAll { $0 == name } }
        return ("", "")
    }

    mutating func killSession(_ command: Command) -> Reply? {
        // The attached session, with no target or by its name or id, goes, and tmux 3.8 tells this client `%exit`
        // after its reply (`answer`). Another goes, and tmux says the sessions changed before its window goes.
        let name = name(in: command.text).map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
        guard let name, name != sessionName, name != "$42" else {
            exited = true
            return ("", "")
        }
        SimulatedSessionChanges.shared.kill(name)
        return ("%sessions-changed\n%unlinked-window-close @\(Self.madeSessionWindowID)\n", "")
    }

    func newDetachedSession(_ command: Command) -> Reply? {
        guard command.words.contains("-d") else { return nil }
        // Another session, which this client doesn't attach to: tmux 3.8 tells it of the session's window,
        // unlinked from its own session, then that the sessions changed.
        guard let name = name(in: command.text) else { return ("", "") }
        SimulatedSessionChanges.shared.make(name)
        return ("%unlinked-window-add @\(Self.madeSessionWindowID)\n%sessions-changed\n", "")
    }

    mutating func refreshClientSize(_ command: Command) -> Reply? {
        guard command.words.contains("-C") else { return nil }
        return (resizeClient(command.words), "")
    }

    mutating func refreshClientPauses(_ command: Command) -> Reply? {
        guard command.words.contains("-A") else { return nil }
        return (pauseOrContinue(command.words), "")
    }

    /// `refresh-client -f pause-after=<s>`: the age tmux pauses a pane at once the client's that far behind on it.
    mutating func refreshClientFlags(_ command: Command) -> Reply? {
        guard let flag = command.words.firstIndex(of: "-f"), flag + 1 < command.words.count else { return nil }
        let prefix = "pause-after="
        let value = command.words[flag + 1]
        guard value.hasPrefix(prefix), let seconds = Int(value.dropFirst(prefix.count)) else { return nil }
        pauseAfter = .seconds(seconds)
        return ("", "")
    }

    // MARK: Options and environment

    func setGlobalEnvironment(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count >= 4, words[1] == "-g" else { return nil }
        store.setEnvironment(words[2], unquoted(words.dropFirst(3).joined(separator: " ")))
        return ("", "")
    }

    func unsetServerOption(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count >= 3, words[1] == "-su" else { return nil }
        store.setServerOption(words[2], nil)
        return ("", "")
    }

    func setServerOptionValue(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count >= 4, words[1] == "-s" else { return nil }
        store.setServerOption(words[2], unquoted(words.dropFirst(3).joined(separator: " ")))
        return ("", "")
    }

    // MARK: Windows

    mutating func newNamedWindow(_ command: Command) -> Reply? {
        (newWindow(named: name(in: command.text)), "")
    }

    mutating func selectTargetWindow(_ command: Command) -> Reply? {
        (target(command.words, "@").map { select($0) } ?? "", "")
    }

    mutating func killTargetWindow(_ command: Command) -> Reply? {
        (target(command.words, "@").map { killWindow($0) } ?? "", "")
    }

    mutating func moveWindow(_ command: Command) -> Reply? {
        let words = command.words
        // `-t :N`: the window takes number N, which tmux refuses when another window has it.
        guard let id = source(words, "@"), let flag = words.firstIndex(of: "-t"), flag + 1 < words.count,
              words[flag + 1].first == ":", let index = Int(words[flag + 1].dropFirst()),
              let position = windows.firstIndex(where: { $0.id == id }),
              !windows.contains(where: { $0.index == index })
        else { return ("", "") }
        windows[position].index = index
        windows.sort { $0.index < $1.index }
        // As tmux 3.8 tells it: the window's new link is added and its old one closed, though the session
        // still has it. The client's window stays the active one.
        return ("%window-add @\(id)\n%session-window-changed $42 @\(activeWindow)\n%window-close @\(id)\n", "")
    }

    mutating func swapWindow(_ command: Command) -> Reply? {
        let words = command.words
        // Each window takes the other's number and keeps its id. tmux 3.8's client stays on a window number,
        // not a window: without `-d` it keeps its number, now perhaps another window's, and tells nothing;
        // with `-d` it takes the target's old number, now the source window's, and tells only when that
        // number differs from the one it was on.
        guard let first = source(words, "@"), let second = target(words, "@"),
              let sourcePosition = windows.firstIndex(where: { $0.id == first }),
              let targetPosition = windows.firstIndex(where: { $0.id == second })
        else { return ("", "") }
        let shownIndex = windows.first { $0.id == activeWindow }?.index
        let targetIndex = windows[targetPosition].index
        (windows[sourcePosition].index, windows[targetPosition].index)
            = (windows[targetPosition].index, windows[sourcePosition].index)
        windows.sort { $0.index < $1.index }
        guard words.contains("-d") else {
            if let holder = windows.first(where: { $0.index == shownIndex }) { activeWindow = holder.id }
            return ("", "")
        }
        activeWindow = first
        return (targetIndex == shownIndex ? "" : "%session-window-changed $42 @\(first)\n", "")
    }

    func selectLayout(_ command: Command) -> Reply? {
        // The simulated layout is always side by side; tmux reports the change all the same.
        guard let id = target(command.words, "@"), let window = windows.first(where: { $0.id == id }) else {
            return ("", "")
        }
        return (layoutChange(window), "")
    }

    mutating func renameWindow(_ command: Command) -> Reply? {
        guard let id = target(command.words, "@"), let index = windows.firstIndex(where: { $0.id == id }),
              let name = name(in: command.text)
        else { return ("", "") }
        windows[index].name = name
        return ("%window-renamed @\(id) \(name)\n", "")
    }

    // MARK: Panes

    mutating func splitWindow(_ command: Command) -> Reply? {
        (split(command.words), "")
    }

    mutating func titlePane(_ command: Command) -> Reply? {
        guard command.words.contains("-T") else { return nil }
        // A title, and only that: tmux doesn't select the pane it titles.
        if let pane = target(command.words, "%"), windows.contains(where: { $0.panes.contains(pane) }),
           let title = name(in: command.text) {
            paneTitles[pane] = title
        }
        return ("", "")
    }

    mutating func selectPaneBeside(_ command: Command) -> Reply? {
        let words = command.words
        guard words.contains(where: { ["-L", "-R", "-U", "-D"].contains($0) }) else { return nil }
        // The simulated layout is side by side: left and up are the pane before, right and down the one after.
        let back = words.contains("-L") || words.contains("-U")
        guard let from = target(words, "%") ?? windows.first(where: { $0.id == activeWindow }).map(activePane(of:)),
              let window = windows.first(where: { $0.panes.contains(from) }),
              let position = window.panes.firstIndex(of: from)
        else { return ("", "") }
        let next = back ? position - 1 : position + 1
        guard window.panes.indices.contains(next) else { return ("", "") }
        return (selectPane(window.panes[next]), "")
    }

    mutating func selectTargetPane(_ command: Command) -> Reply? {
        // tmux keeps a zoomed window zoomed, on the newly selected pane, only with -Z.
        (target(command.words, "%").map { selectPane($0, keepingZoom: command.words.contains("-Z")) } ?? "", "")
    }

    mutating func resizeTargetPane(_ command: Command) -> Reply? {
        (resizePane(command.words), "")
    }

    mutating func killTargetPane(_ command: Command) -> Reply? {
        (target(command.words, "%").map { killPane($0) } ?? "", "")
    }

    mutating func joinTargetPane(_ command: Command) -> Reply? {
        guard let pane = source(command.words, "%"), let beside = target(command.words, "%") else { return ("", "") }
        return (joinPane(pane, beside: beside), "")
    }
}
#endif
