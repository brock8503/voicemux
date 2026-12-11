#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// What the simulated server answers each control-mode command with.
extension SimulatedTmuxServer {
    mutating func run(_ command: String) -> (notifications: String, output: String) {
        let words = command.split(separator: " ").map(String.init)
        switch words.first {
        case "display-message" where command.contains("#{version}"):
            // tmux 3.1 can't pause a pane, so the client recaptures without; from 3.2 it pauses the pane first.
            return ("", redraw.pausesForRecaptures ? "3.4\n" : "3.1\n")
        case "display-message" where command.contains("#{@voicemux-rev}"):
            // The plugin's revision, which never changes: the options are read once, on attach.
            return ("", "1\n")
        case "display-message" where command.contains("#{client_name}") && command.contains("#{session_id}"):
            // The menu's own client and session, as the other-clients query reads them.
            return ("", "\(clientName)\t$42\n")
        case "list-clients" where command.contains("#{client_name}") && command.contains("#{session_id}"):
            // This client and any others, all on the one session.
            return ("", ([clientName] + otherClientNames).map { "\($0)\t$42\n" }.joined())
        case "display-message" where command.contains("#{client_name}"):
            return ("", clientName + "\n")
        case "display-message" where command.contains("#{session_name}"):
            return ("", sessionName + "\n")
        case "rename-session":
            if let name = name(in: command) { sessionName = name }
            return ("", "")
        case "detach-client":
            if let name = name(in: command) { otherClientNames.removeAll { $0 == name } }
            return ("", "")
        case "kill-session":
            // The attached session goes on, simulated; tmux answers all the same. Another session goes, and tmux 3.8
            // says the sessions changed before the killed session's window goes.
            guard let name = name(in: command).map({ $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }),
                  name != sessionName
            else { return ("", "") }
            SimulatedSessionChanges.shared.kill(name)
            return ("%sessions-changed\n%unlinked-window-close @\(Self.madeSessionWindowID)\n", "")
        case "display-message" where command.contains("#{session_created}"):
            store.countIdentityQuery()
            let identity = Self.identity
            let fields = answersIdentityQuery
                ? "\(identity.serverPID) $\(identity.sessionID) \(identity.sessionCreated)" : "  "
            return ("", "\(TmuxServerIdentity.linePrefix) \(fields)\n")
        case "display-message" where command.contains("#{session_id}"):
            return ("", "$42\n")
        case "set-environment" where words.count >= 4 && words[1] == "-g":
            store.setEnvironment(words[2], unquoted(words.dropFirst(3).joined(separator: " ")))
            return ("", "")
        case "show-environment" where words.count >= 3 && words[1] == "-g":
            return ("", store.environment(words[2]).map { "\(words[2])=\($0)\n" } ?? "")
        case "set-option" where words.count >= 3 && words[1] == "-su":
            store.setServerOption(words[2], nil)
            return ("", "")
        case "set-option" where words.count >= 4 && words[1] == "-s":
            store.setServerOption(words[2], unquoted(words.dropFirst(3).joined(separator: " ")))
            return ("", "")
        case "show-options" where words.count == 3 && words[1] == "-gv":
            // One option's value, for the client's key bindings.
            return ("", keys.options[words[2]].map { $0 + "\n" } ?? "")
        case "list-keys" where words.count == 3 && words[1] == "-T":
            return ("", words[2] == "prefix" ? keys.prefixTable : "")
        case "split-window":
            return (split(words), "")
        case "show-options" where words.contains("-s"):
            return ("", store.allServerOptions.sorted { $0.key < $1.key }.map { "\($0.key) \"\($0.value)\"\n" }.joined())
        case "show-options":
            return ("", optionLines)
        case "list-windows" where command.contains("#{window_layout}"):
            return ("", windows.map(windowRecord).joined())
        case "list-windows" where command.contains("#{window_zoomed_flag}"):
            return ("", windows.map { "@\($0.id) \(isZoomed($0) ? 1 : 0) \n" }.joined())
        case "list-windows" where command.contains("#{window_index}"):
            return ("", windows.map { "@\($0.id) \($0.index)\n" }.joined())
        case "display-message" where command.contains("-t %") && command.contains("#{pane_width}"):
            // A recapture's state of the one pane, in list-panes' format, as tmux prints it. Without it the client
            // keeps the pane's old history under the recaptured one.
            guard let pane = target(words, "%"),
                  let window = windows.first(where: { $0.panes.contains(pane) })
            else { return ("", "") }
            return ("", paneRecord(pane, in: window))
        case "display-message" where command.contains("-t %") && command.hasSuffix(" '#{pane_current_command}'"):
            // The shell history's question, the format alone: a recapture's pane state names the command too, among
            // its other fields, and is answered above.
            return ("", target(words, "%").map { paneCommand(of: $0) + "\n" } ?? "")
        case "list-panes" where command.contains("#{pane_title}"):
            // The navigation menu's titles query: each pane at a shell prompt, or running its `paneCommands` program,
            // with its `paneAgentStates` state, if any.
            return ("", windows.flatMap { window in
                window.panes.enumerated().map { position, pane in
                    "%\(pane) \(window.index) \(position)\t\(paneAgentStates[pane] ?? "")\t\(paneCommand(of: pane))\t\(paneTitles[pane] ?? paneCommand(of: pane))\n"
                }
            }.joined())
        case "list-panes" where command.contains("-F '#{pane_id};#{pane_current_command};#{pane_current_path}'"):
            // GhosttyKit's metadata refresh for a window's panes: each at a shell prompt in the home folder.
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap(\.panes).map { "%\($0);\(paneCommand(of: $0));/home/demo\n" }.joined())
        case "list-panes" where command.hasSuffix(" -F '\(TmuxAlternateScreenMonitor.format)'"):
            // The app's alternate screen query: whether each of a window's panes is on its alternate screen.
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap(\.panes).map { "%\($0) \(alternatePanes.contains($0) ? 1 : 0)\n" }.joined())
        case "refresh-client" where words.contains("-C"):
            return (resizeClient(words), "")
        case "refresh-client" where words.contains("-A"):
            return ("", pauseOrContinue(words))
        case "capture-pane" where rulerWidths != nil:
            return ("", rulerCapture(words))
        case "capture-pane" where hasPrinted && scrollbackLines > 0:
            return ("", capture(words))
        case "list-panes":
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap { window in window.panes.map { paneRecord($0, in: window) } }.joined())
        case "new-window":
            return (newWindow(named: name(in: command)), "")
        case "select-window":
            return (target(words, "@").map { select($0) } ?? "", "")
        case "select-pane" where words.contains("-T"):
            // A title, and only that: tmux doesn't select the pane it titles.
            if let pane = target(words, "%"), windows.contains(where: { $0.panes.contains(pane) }), let title = name(in: command) {
                paneTitles[pane] = title
            }
            return ("", "")
        case "select-pane" where words.contains(where: { ["-L", "-R", "-U", "-D"].contains($0) }):
            // The simulated layout is side by side: left and up are the pane before, right and down the one after.
            let back = words.contains("-L") || words.contains("-U")
            guard let from = target(words, "%") ?? windows.first(where: { $0.id == activeWindow }).map(activePane(of:)),
                  let window = windows.first(where: { $0.panes.contains(from) }),
                  let position = window.panes.firstIndex(of: from)
            else { return ("", "") }
            let next = back ? position - 1 : position + 1
            guard window.panes.indices.contains(next) else { return ("", "") }
            return (selectPane(window.panes[next]), "")
        case "select-pane":
            // tmux keeps a zoomed window zoomed, on the newly selected pane, only with -Z.
            return (target(words, "%").map { selectPane($0, keepingZoom: words.contains("-Z")) } ?? "", "")
        case "resize-pane":
            return (resizePane(words), "")
        case "kill-pane":
            return (target(words, "%").map { killPane($0) } ?? "", "")
        case "kill-window":
            return (target(words, "@").map { killWindow($0) } ?? "", "")
        case "new-session" where words.contains("-d"):
            // Another session, which this client doesn't attach to: tmux 3.8 tells it of the session's window,
            // unlinked from its own session, then that the sessions changed.
            guard let name = name(in: command) else { return ("", "") }
            SimulatedSessionChanges.shared.make(name)
            return ("%unlinked-window-add @\(Self.madeSessionWindowID)\n%sessions-changed\n", "")
        case "join-pane":
            guard let pane = source(words, "%"), let beside = target(words, "%") else { return ("", "") }
            return (joinPane(pane, beside: beside), "")
        case "move-window":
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
        case "swap-window":
            // Each window takes the other's number and keeps its id. tmux 3.8's client stays on a window number,
            // not a window: without `-d` it keeps its number, now perhaps another window's, and tells nothing;
            // with `-d` it takes the target's old number, now the source window's, and tells only when that
            // number differs from the one it was on.
            guard let first = source(words, "@"), let second = target(words, "@"),
                  let a = windows.firstIndex(where: { $0.id == first }),
                  let b = windows.firstIndex(where: { $0.id == second })
            else { return ("", "") }
            let shownIndex = windows.first { $0.id == activeWindow }?.index
            let targetIndex = windows[b].index
            (windows[a].index, windows[b].index) = (windows[b].index, windows[a].index)
            windows.sort { $0.index < $1.index }
            guard words.contains("-d") else {
                if let holder = windows.first(where: { $0.index == shownIndex }) { activeWindow = holder.id }
                return ("", "")
            }
            activeWindow = first
            return (targetIndex == shownIndex ? "" : "%session-window-changed $42 @\(first)\n", "")
        case "select-layout":
            // The simulated layout is always side by side; tmux reports the change all the same.
            guard let id = target(words, "@"), let window = windows.first(where: { $0.id == id }) else { return ("", "") }
            return (layoutChange(window), "")
        case "rename-window":
            guard let id = target(words, "@"), let index = windows.firstIndex(where: { $0.id == id }),
                  let name = name(in: command)
            else { return ("", "") }
            windows[index].name = name
            return ("%window-renamed @\(id) \(name)\n", "")
        default:
            return ("", "")
        }
    }
}
#endif
