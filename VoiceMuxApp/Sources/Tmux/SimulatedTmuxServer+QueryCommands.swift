#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's answers to the commands that only ask: `display-message`, the lists, the options and
// environment it shows, and `capture-pane`.
extension SimulatedTmuxServer {
    // MARK: display-message

    func displayVersion(_ command: Command) -> Reply? {
        guard command.text.contains("#{version}") else { return nil }
        // tmux 3.1 can't pause a pane, so the client recaptures without; from 3.2 it pauses the pane first.
        return ("", redraw.pausesForRecaptures ? "3.4\n" : "3.1\n")
    }

    func displayPluginRevision(_ command: Command) -> Reply? {
        guard command.text.contains("#{@voicemux-rev}") else { return nil }
        // The plugin's revision, which never changes: the options are read once, on attach.
        return ("", "1\n")
    }

    func displayClientAndSession(_ command: Command) -> Reply? {
        guard command.text.contains("#{client_name}"), command.text.contains("#{session_id}") else { return nil }
        // The menu's own client and session, as the other-clients query reads them.
        return ("", "\(clientName)\t$42\n")
    }

    func displayClientName(_ command: Command) -> Reply? {
        guard command.text.contains("#{client_name}") else { return nil }
        return ("", clientName + "\n")
    }

    func displaySessionName(_ command: Command) -> Reply? {
        guard command.text.contains("#{session_name}") else { return nil }
        return ("", sessionName + "\n")
    }

    func displayIdentity(_ command: Command) -> Reply? {
        guard command.text.contains("#{session_created}") else { return nil }
        store.countIdentityQuery()
        let identity = Self.identity
        let fields = answersIdentityQuery
            ? "\(identity.serverPID) $\(identity.sessionID) \(identity.sessionCreated)" : "  "
        return ("", "\(TmuxServerIdentity.linePrefix) \(fields)\n")
    }

    func displaySessionID(_ command: Command) -> Reply? {
        guard command.text.contains("#{session_id}") else { return nil }
        return ("", "$42\n")
    }

    func displayPaneState(_ command: Command) -> Reply? {
        guard command.text.contains("-t %"), command.text.contains("#{pane_width}") else { return nil }
        // A recapture's state of the one pane, in list-panes' format, as tmux prints it. Without it the client
        // keeps the pane's old history under the recaptured one.
        guard let pane = target(command.words, "%"),
              let window = windows.first(where: { $0.panes.contains(pane) })
        else { return ("", "") }
        return ("", paneRecord(pane, in: window))
    }

    func displayPaneCommand(_ command: Command) -> Reply? {
        guard command.text.contains("-t %"), command.text.hasSuffix(" '#{pane_current_command}'") else { return nil }
        // The shell history's question, the format alone: a recapture's pane state names the command too, among
        // its other fields, and is answered above.
        return ("", target(command.words, "%").map { paneCommand(of: $0) + "\n" } ?? "")
    }

    // MARK: Lists

    func listClients(_ command: Command) -> Reply? {
        guard command.text.contains("#{client_name}"), command.text.contains("#{session_id}") else { return nil }
        // This client and any others, all on the one session.
        return ("", ([clientName] + otherClientNames).map { "\($0)\t$42\n" }.joined())
    }

    func listWindowLayouts(_ command: Command) -> Reply? {
        guard command.text.contains("#{window_layout}") else { return nil }
        return ("", windows.map(windowRecord).joined())
    }

    func listWindowZooms(_ command: Command) -> Reply? {
        guard command.text.contains("#{window_zoomed_flag}") else { return nil }
        return ("", windows.map { "@\($0.id) \(isZoomed($0) ? 1 : 0) \n" }.joined())
    }

    func listWindowIndexes(_ command: Command) -> Reply? {
        guard command.text.contains("#{window_index}") else { return nil }
        return ("", windows.map { "@\($0.id) \($0.index)\n" }.joined())
    }

    func listPaneTitles(_ command: Command) -> Reply? {
        guard command.text.contains("#{pane_title}") else { return nil }
        // The navigation menu's titles query: each pane at a shell prompt, or running its `paneCommands` program,
        // with its `paneAgentStates` state, if any.
        return ("", windows.flatMap { window in
            window.panes.enumerated().map { position, pane in
                let program = paneCommand(of: pane)
                let number = position + paneBaseIndex
                return "%\(pane) \(window.index) \(number)\t\(paneAgentStates[pane] ?? "")\t\(program)\t"
                    + "\(paneTitles[pane] ?? program)\n"
            }
        }.joined())
    }

    func listPaneMetadata(_ command: Command) -> Reply? {
        guard command.text.contains("-F '#{pane_id};#{pane_current_command};#{pane_current_path}'") else {
            return nil
        }
        // GhosttyKit's metadata refresh for a window's panes: each at a shell prompt in the home folder.
        let shown = target(command.words, "@").map { id in windows.filter { $0.id == id } } ?? windows
        return ("", shown.flatMap(\.panes).map { "%\($0);\(paneCommand(of: $0));/home/demo\n" }.joined())
    }

    func listAlternateScreens(_ command: Command) -> Reply? {
        guard command.text.hasSuffix(" -F '\(TmuxAlternateScreenMonitor.format)'") else { return nil }
        // The app's alternate screen query: whether each of a window's panes is on its alternate screen.
        let shown = target(command.words, "@").map { id in windows.filter { $0.id == id } } ?? windows
        return ("", shown.flatMap(\.panes).map { "%\($0) \(alternatePanes.contains($0) ? 1 : 0)\n" }.joined())
    }

    func listPanes(_ command: Command) -> Reply? {
        let shown = target(command.words, "@").map { id in windows.filter { $0.id == id } } ?? windows
        return ("", shown.flatMap { window in window.panes.map { paneRecord($0, in: window) } }.joined())
    }

    // MARK: Options, environment and keys

    func showGlobalEnvironment(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count >= 3, words[1] == "-g" else { return nil }
        return ("", store.environment(words[2]).map { "\(words[2])=\($0)\n" } ?? "")
    }

    func showOption(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count == 3, words[1] == "-gv" else { return nil }
        // One option's value, for the client's key bindings.
        return ("", keys.options[words[2]].map { $0 + "\n" } ?? "")
    }

    func showServerOptions(_ command: Command) -> Reply? {
        guard command.words.contains("-s") else { return nil }
        return ("", store.allServerOptions.sorted { $0.key < $1.key }.map { "\($0.key) \"\($0.value)\"\n" }.joined())
    }

    func showOptions(_ command: Command) -> Reply? {
        ("", optionLines)
    }

    func listKeys(_ command: Command) -> Reply? {
        let words = command.words
        guard words.count == 3, words[1] == "-T" else { return nil }
        return ("", words[2] == "prefix" ? keys.prefixTable : "")
    }

    // MARK: capture-pane

    func captureRulers(_ command: Command) -> Reply? {
        guard rulerWidths != nil else { return nil }
        return ("", rulerCapture(command.words))
    }

    func capturePane(_ command: Command) -> Reply? {
        guard hasPrinted, scrollbackLines > 0 else { return nil }
        return ("", capture(command.words))
    }
}
#endif
