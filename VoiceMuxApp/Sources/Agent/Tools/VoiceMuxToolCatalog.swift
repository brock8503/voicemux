import Foundation

enum VoiceMuxToolCatalog {
    static func all(fullControl: Bool) -> [VoiceMuxToolDefinition] {
        (fullControl ? tools : tools.filter { $0.name != "tmux" }) + viewTools + sessionTools
    }

    typealias Handler = @MainActor @Sendable (AgentToolArguments, any VoiceMuxAppControlling) async throws -> AgentToolOutput

    private static func tool(
        _ name: String,
        _ description: String,
        _ tier: AgentToolTier,
        needsTerminal: Bool = false,
        _ properties: [String: JSONSchema] = [:],
        required: [String] = [],
        handler: @escaping Handler
    ) -> VoiceMuxToolDefinition {
        VoiceMuxToolDefinition(
            name: name,
            description: description,
            tier: tier,
            parameters: .object(properties: properties, required: required),
            needsTerminal: needsTerminal,
            handler: handler
        )
    }

    private static let tools: [VoiceMuxToolDefinition] = [
        tool("list_servers",
             "Returns the saved servers with name, host and connection state. Use first when the user names a machine or you need a server name for open_session.",
             .read) { _, control in
            AgentToolOutput(["servers": try JSONValue(encoding: control.servers())])
        },
        tool("list_sessions",
             "Returns the tmux sessions on a server, with names and attached state. Use to find a session name before open_session or kill_session.",
             .read,
             ["server": .string(
                description: "Server name as returned by list_servers. Defaults to the open terminal's server."
             )]) { args, control in
            let server = try args.stringIfPresent("server") ?? openServer(control)
            let sessions = try await control.sessions(onServer: server)
            return AgentToolOutput(["server": .string(server), "sessions": try JSONValue(encoding: sessions)])
        },
        tool("get_screen_state",
             "Returns the current screen (home or terminal), the open server, session, window and pane, and the list of windows and panes. Use when you need to know where the user is before acting.",
             .read) { _, control in try object(control.screen) },
        tool("read_pane",
             "Returns the last N lines of a pane as plain text (max 4 KB, most recent kept; default 60 lines, up to 500). Use after run_command or when the user asks what is on screen. Defaults to the focused pane.",
             .read,
             needsTerminal: true,
             ["pane": .string(description: "Pane id such as %3. Defaults to the focused pane."),
              "lines": .integer(description: "How many trailing lines to return. Default 60.", minimum: 1, maximum: 500)]) { args, control in
            let pane = try args.stringIfPresent("pane")
            let lines = try args.int("lines", default: 60, in: 1...500)
            return try object(await control.readPane(pane, lines: lines))
        },
        tool("get_settings",
             "Returns the current terminal settings: theme, font size, the available theme names, and where each setting comes from (sources: tmux for the server's tmux options, device for a choice made on this iPhone, default). Use before update_settings.",
             .read) { _, control in settingsOutput(control) },
        tool("open_session",
             "Connects to a server and opens a session in the terminal; returns ok and the resulting screen state. If the session isn't on screen in time, returns ok false and a message: call get_screen_state before trying again. Use when the user wants to go to a specific session.",
             .navigate,
             ["server": .string(description: "Server name from list_servers."),
              "session": .string(description: "Session name from list_sessions.")],
             required: ["server", "session"]) { args, control in
            let server = try args.string("server")
            let session = try args.string("session")
            guard try await control.openSession(server: server, session: session) else {
                return try object(control.screen, adding: [
                    "ok": .bool(false),
                    "message": .string("\(session) didn't open in time. It may still be connecting. Call get_screen_state to check before calling open_session again."),
                ])
            }
            return try screenOutput(control)
        },
        tool("switch_session",
             "Switches the open terminal to another session on the same server; returns the new screen state. Use for moving between sessions without reconnecting.",
             .navigate,
             needsTerminal: true,
             ["session": .string(description: "Session name from list_sessions.")],
             required: ["session"]) { args, control in
            try control.switchSession(try args.string("session"))
            return try screenOutput(control)
        },
        tool("focus_window",
             "Selects a window in the open session and returns the screen state. Use when the user asks to go to a window by name or index.",
             .navigate,
             needsTerminal: true,
             ["window": .string(description: "Window name, index or id from get_screen_state.")],
             required: ["window"]) { args, control in
            try await focusing(window: try args.string("window"), control)
        },
        tool("focus_pane",
             "Focuses a pane in the current window and returns the screen state. Use before type_text or read_pane when another pane is meant.",
             .navigate,
             needsTerminal: true,
             ["pane": .string(description: "Pane id such as %3 from get_screen_state.")],
             required: ["pane"]) { args, control in
            try await focusing(pane: try args.string("pane"), control)
        },
        tool("zoom_pane",
             "Zooms or unzooms the focused pane and returns the screen state. Use when the user wants a pane full screen or the normal layout back.",
             .navigate,
             needsTerminal: true,
             ["zoomed": .boolean(description: "true to zoom, false to restore.")],
             required: ["zoomed"]) { args, control in
            try control.setPaneZoomed(try args.bool("zoomed"))
            return try screenOutput(control)
        },
        tool("go_home",
             "Leaves the terminal and shows the home screen; returns the screen state. Use when the user asks to go back or pick another server.",
             .navigate) { _, control in
            await control.goHome()
            return try screenOutput(control)
        },
        tool("type_text",
             "Types text into the focused pane, optionally pressing Enter; returns ok. Use for answering prompts or typing into editors. To run a shell command and see its output, use run_command.",
             .act,
             needsTerminal: true,
             ["text": .string(description: "Text to type literally."),
              "pane": .string(description: "Pane id such as %3. Defaults to the focused pane."),
              "submit": .boolean(description: "Press Enter after typing. Default false.")],
             required: ["text"]) { args, control in
            try await control.typeText(try typedText(args), submit: try args.bool("submit", default: false), pane: try args.stringIfPresent("pane"))
            return ok
        },
        tool("send_keys",
             "Sends tmux key names (for example C-c, Enter, Escape, Up) to the focused pane; returns ok. Use for control keys that type_text cannot express.",
             .act,
             needsTerminal: true,
             ["keys": .array(items: .string(description: "A tmux key name."), description: "Key names in order."),
              "pane": .string(description: "Pane id such as %3. Defaults to the focused pane.")],
             required: ["keys"]) { args, control in
            try await control.sendKeys(try keys(args), pane: try args.stringIfPresent("pane"))
            return ok
        },
        tool("run_command",
             "Types a shell command in a pane and presses Enter; returns ok and the pane output once the command finishes (max 4 KB, secrets redacted). If it is still running when the wait ends, still_running is true and note says what to do: call read_pane later to see the rest. Use when the user asks to run something. Defaults to the focused pane.",
             .act,
             needsTerminal: true,
             ["command": .string(description: "The shell command line."),
              "pane": .string(description: "Pane id such as %3. Defaults to the focused pane.")],
             required: ["command"]) { args, control in
            let command = try commandLine(args)
            let pane = try args.stringIfPresent("pane")
            let output = try await control.runCommand(command, pane: pane, budget: args.budget ?? AgentToolTimeouts().long)
            return try object(output, adding: ["ok": .bool(true)])
        },
        tool("new_window",
             "Creates a window in the open session and focuses it; returns ok. The new window may take a moment to appear: call get_screen_state to see it. Use when the user wants a fresh shell.",
             .act,
             needsTerminal: true,
             ["name": .string(description: "Optional window name.")]) { args, control in
            try control.newWindow(name: try args.stringIfPresent("name"))
            return ok
        },
        tool("split_pane",
             "Splits the focused pane and focuses the new one; returns ok. The new pane may take a moment to appear: call get_screen_state to see it. Use when the user wants a second shell side by side or stacked.",
             .act,
             needsTerminal: true,
             ["direction": .string(description: "right for side by side, down for stacked.", enumValues: ["right", "down"]),
              "pane": .string(description: "Pane id such as %3. Defaults to the focused pane.")],
             required: ["direction"]) { args, control in
            try control.splitPane(try direction(args), pane: try args.stringIfPresent("pane"))
            return ok
        },
        tool("rename_window",
             "Renames a window and returns ok. Use when the user asks to label a window.",
             .act,
             needsTerminal: true,
             ["window": .string(description: "Window name, index or id to rename."),
              "name": .string(description: "The new name.")],
             required: ["window", "name"]) { args, control in
            let window = try args.string("window")
            try control.renameWindow(window, to: try args.string("name"))
            return ok
        },
        tool("run_shortcut",
             "Runs a saved shortcut by name (a stored key sequence or command), or an alias from the pane's server's tmux config by name or label; returns ok. Use when the user names one of their shortcuts.",
             .act,
             needsTerminal: true,
             ["name": .string(description: "Shortcut name as saved in VoiceMux."),
              "pane": .string(description: "Pane id such as %3. Defaults to the focused pane.")],
             required: ["name"]) { args, control in
            try await control.runShortcut(named: try args.string("name"), pane: try args.stringIfPresent("pane"))
            return ok
        },
        tool("update_settings",
             "Changes the terminal theme and/or font size and returns the new settings. Use when the user asks for a different look. Font size is 5 to 24.",
             .act,
             ["theme": .string(description: "Theme name.", enumValues: TerminalTheme.allCases.map(\.rawValue)),
              "font_size": .integer(description: "Font size in points.", minimum: 5, maximum: 24)]) { args, control in
            let change = try settingsChange(args)
            await control.updateSettings(theme: change.theme, fontSize: change.fontSize)
            var output = settingsOutput(control).object
            output["ok"] = .bool(true)
            return AgentToolOutput(output)
        },
        tool("close_pane",
             "Closes a pane, ending its process; returns ok. Destructive: use only when the user asks to close it.",
             .destructive,
             needsTerminal: true,
             ["pane": .string(description: "Pane id such as %3.")],
             required: ["pane"]) { args, control in
            try control.closePane(try args.string("pane"))
            return ok
        },
        tool("close_window",
             "Closes a window and all its panes; returns ok. Destructive: use only when the user asks to close it.",
             .destructive,
             needsTerminal: true,
             ["window": .string(description: "Window name, index or id.")],
             required: ["window"]) { args, control in
            try control.closeWindow(try args.string("window"))
            return ok
        },
        tool("kill_session",
             "Kills a tmux session and everything running in it; returns ok. Destructive, tmux only: use only when the user asks to kill it.",
             .destructive,
             ["session": .string(description: "Session name from list_sessions.")],
             required: ["session"]) { args, control in
            try await control.killSession(try args.string("session"))
            return ok
        },
        tool("disconnect",
             "Disconnects the named session (default: the one on screen); returns ok. Processes keep running on the server. Use when the user asks to disconnect.",
             .destructive,
             ["session": .string(description: "Session name. Defaults to the session on screen.")]) { args, control in
            try await control.disconnect(try args.stringIfPresent("session"))
            return ok
        },
        tool("tmux",
             "Runs a raw tmux command and returns its output (max 4 KB, secrets redacted). Escape hatch for anything the other tools cannot do; prefer them first. Destructive, tmux only.",
             .destructive,
             needsTerminal: true,
             ["args": .array(items: .string(description: "One tmux argument."), description: "Arguments after the tmux binary, for example [\"list-windows\", \"-a\"].")],
             required: ["args"]) { args, control in
            let command = try tmuxCommand(args)
            if case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) {
                throw AgentControlError.failed(reason)
            }
            return AgentToolOutput(["output": .string(try await control.tmux(command))])
        },
    ]

    // MARK: Handler helpers

    private static let ok = AgentToolOutput(["ok": .bool(true)])

    /// `value` encoded as a JSON object, with `extra` fields merged in.
    private static func object(_ value: some Encodable, adding extra: [String: JSONValue] = [:]) throws -> AgentToolOutput {
        guard case .object(let fields) = try JSONValue(encoding: value) else {
            throw AgentControlError.failed("The tool produced an unexpected result.")
        }
        return AgentToolOutput(fields.merging(extra) { _, new in new })
    }

    /// `{"ok":true}` plus the screen state the action left behind.
    @MainActor static func screenOutput(_ control: any VoiceMuxAppControlling) throws -> AgentToolOutput {
        try object(control.screen, adding: ["ok": .bool(true)])
    }

    @MainActor private static func settingsOutput(_ control: any VoiceMuxAppControlling) -> AgentToolOutput {
        let settings = control.settings()
        let sources = control.settingSources()
        func source(_ key: TerminalSettingKey) -> JSONValue {
            switch sources[key] ?? .builtIn {
            case .tmux: .string("tmux")
            case .thisDevice: .string("device")
            case .builtIn: .string("default")
            }
        }
        return AgentToolOutput([
            "theme": .string(settings.theme.rawValue),
            "font_size": settings.fontSize.map { .number(Double($0)) } ?? .null,
            "themes": .array(TerminalTheme.allCases.map { .string($0.rawValue) }),
            "sources": .object(["theme": source(.theme), "fontSize": source(.fontSize)]),
        ])
    }

    static func keys(_ args: AgentToolArguments) throws -> [AgentKey] {
        let names = try args.strings("keys")
        guard !names.isEmpty else { throw AgentToolArgumentError.invalid("keys", message: "keys must not be empty.") }
        return try names.map(AgentKeyParser.parse)
    }

    static func direction(_ args: AgentToolArguments) throws -> AgentSplitDirection {
        guard let direction = AgentSplitDirection(rawValue: try args.string("direction")) else {
            throw AgentToolArgumentError.invalid("direction", message: "direction must be right or down.")
        }
        return direction
    }

    static func settingsChange(_ args: AgentToolArguments) throws -> (theme: TerminalTheme?, fontSize: Float32?) {
        let themeName = try args.stringIfPresent("theme")
        let fontSize = try args.intIfPresent("font_size")
        guard themeName != nil || fontSize != nil else {
            throw AgentToolArgumentError.invalid("theme", message: "Provide theme, font_size, or both.")
        }
        var theme: TerminalTheme?
        if let themeName {
            guard let parsed = TerminalTheme(rawValue: themeName) else {
                let names = TerminalTheme.allCases.map(\.rawValue).joined(separator: ", ")
                throw AgentToolArgumentError.invalid("theme", message: "theme must be one of: \(names).")
            }
            theme = parsed
        }
        let range = Int(TerminalSettings.minimumFontSize)...Int(TerminalSettings.maximumFontSize)
        if let fontSize, !range.contains(fontSize) {
            throw AgentToolArgumentError.outOfRange("font_size", range)
        }
        return (theme, fontSize.map(Float32.init))
    }

    /// `text` for type_text: anything but control characters other than tab.
    static func typedText(_ args: AgentToolArguments) throws -> String {
        let text = try args.string("text")
        guard !containsControl(text) else {
            throw AgentToolArgumentError.invalid(
                "text",
                message: "text can't contain control characters other than tab. Use submit to press Enter, or send_keys for control keys."
            )
        }
        return text
    }

    /// `command` for run_command: one line with no control characters other than tab.
    static func commandLine(_ args: AgentToolArguments) throws -> String {
        let command = try args.string("command")
        guard !containsControl(command) else {
            throw AgentToolArgumentError.invalid(
                "command",
                message: "command can't contain control characters other than tab. Pass one command line; Enter is pressed for you."
            )
        }
        return command
    }

    private static func containsControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0 != "\t" && $0.properties.generalCategory == .control }
    }

    /// Characters a tmux argument can carry bare; anything else is single-quoted.
    private static let bareTmuxCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_%.:/=@,+")

    /// The `args` array as one tmux command line in which each element stays
    /// one argument: `;`, `#`, `$`, `~`, braces and spaces are quoted so they
    /// can't chain or expand. Line breaks and control characters are refused
    /// because control mode would read them as the end of the command.
    static func tmuxCommand(_ args: AgentToolArguments) throws -> String {
        let words = try args.strings("args")
        guard let first = words.first else { throw AgentToolArgumentError.invalid("args", message: "args must not be empty.") }
        guard !first.contains(" ") else {
            throw AgentToolArgumentError.invalid("args", message: "Pass each tmux argument as its own array element.")
        }
        let hasControl = words.contains { word in
            word.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
        guard !hasControl else {
            throw AgentToolArgumentError.invalid("args", message: "args can't contain line breaks or control characters.")
        }
        return words.map { word in
            if !word.isEmpty, word.allSatisfy(bareTmuxCharacters.contains) { return word }
            return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }.joined(separator: " ")
    }
}

extension VoiceMuxToolCatalog {
    /// The open terminal's server, for a tool whose server was left out; with none open, the server is required.
    @MainActor fileprivate static func openServer(_ control: any VoiceMuxAppControlling) throws -> String {
        guard case .terminal(let terminal) = control.screen else {
            throw AgentControlError.failed("server is required on the home screen: use a name from list_servers.")
        }
        return terminal.server
    }
}
