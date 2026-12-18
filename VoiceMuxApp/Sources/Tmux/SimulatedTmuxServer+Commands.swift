#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// What the simulated server answers each control-mode command with: a table of handlers by command name.
extension SimulatedTmuxServer {
    /// A command's notifications, sent before its reply block, and the block's output.
    typealias Reply = (notifications: String, output: String)

    /// One command, as the handlers read it: its text and its words.
    struct Command: Sendable {
        let text: String
        let words: [String]

        init(_ text: String) {
            self.text = text
            words = text.split(separator: " ").map(String.init)
        }
    }

    /// One kind of a command: its reply, or nil when the command isn't of its kind and the next handler for the
    /// command's name is asked.
    typealias Handler = @Sendable (inout SimulatedTmuxServer, Command) -> Reply?

    /// The handlers of each command the server answers, asked in order; a command none answers succeeds with no
    /// output, as most of tmux's do.
    static let commands: [String: [Handler]] = [
        "display-message": [
            { $0.displayWindowFormat($1) }, { $0.displayVersion($1) }, { $0.displayPluginRevision($1) },
            { $0.displayClientAndSession($1) },
            { $0.displayClientName($1) }, { $0.displaySessionName($1) }, { $0.displayIdentity($1) },
            { $0.displaySessionID($1) }, { $0.displayPaneState($1) }, { $0.displayPaneCommand($1) },
            { $0.displayPaneHistory($1) }
        ],
        "list-clients": [{ $0.listClients($1) }],
        "rename-session": [{ $0.renameSession($1) }],
        "detach-client": [{ $0.detachClient($1) }],
        "kill-session": [{ $0.killSession($1) }],
        "new-session": [{ $0.newDetachedSession($1) }],
        "set-environment": [{ $0.setGlobalEnvironment($1) }],
        "show-environment": [{ $0.showGlobalEnvironment($1) }],
        "set-option": [
            { $0.setWindowOption($1) }, { $0.unsetServerOption($1) }, { $0.setServerOptionValue($1) },
            { $0.setPaneBorderStatus($1) }
        ],
        "show-options": [{ $0.showOption($1) }, { $0.showServerOptions($1) }, { $0.showOptions($1) }],
        "list-keys": [{ $0.listKeys($1) }],
        "split-window": [{ $0.splitWindow($1) }],
        "list-windows": [{ $0.listWindowLayouts($1) }, { $0.listWindowZooms($1) }, { $0.listWindowIndexes($1) }],
        "list-panes": [
            { $0.listPaneTitles($1) }, { $0.listPaneMetadata($1) }, { $0.listAlternateScreens($1) },
            { $0.listPanes($1) }
        ],
        "refresh-client": [
            { $0.refreshClientSize($1) }, { $0.refreshClientPauses($1) }, { $0.subscribeToPaneSizes($1) },
            { $0.refreshClientFlags($1) }
        ],
        "capture-pane": [{ $0.captureRulers($1) }, { $0.capturePane($1) }],
        "new-window": [{ $0.newNamedWindow($1) }],
        "select-window": [{ $0.selectTargetWindow($1) }],
        "select-pane": [{ $0.titlePane($1) }, { $0.selectPaneBeside($1) }, { $0.selectTargetPane($1) }],
        "resize-pane": [{ $0.resizeTargetPane($1) }],
        "kill-pane": [{ $0.killTargetPane($1) }],
        "kill-window": [{ $0.killTargetWindow($1) }],
        "join-pane": [{ $0.joinTargetPane($1) }],
        "move-window": [{ $0.moveWindow($1) }],
        "swap-window": [{ $0.swapWindow($1) }],
        "select-layout": [{ $0.selectLayout($1) }],
        "rename-window": [{ $0.renameWindow($1) }]
    ]

    mutating func run(_ text: String) -> Reply {
        let command = Command(text)
        for handler in Self.commands[command.words.first ?? ""] ?? [] {
            if let reply = handler(&self, command) { return reply }
        }
        return ("", "")
    }
}
#endif
