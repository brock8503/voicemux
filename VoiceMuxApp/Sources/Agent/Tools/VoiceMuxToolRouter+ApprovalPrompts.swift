import Foundation

/// What an approval card shows for each tool that asks first. Each prompt reads its fields with the validators
/// the tool's handler uses, so bad arguments fail before the user is asked.
extension VoiceMuxToolRouter {
    struct ApprovalPrompt {
        let title: String
        let detail: String
        /// Set when the detail is already escaped, so quoted parts keep their quotes unambiguous.
        var escapedDetail: String?
        /// The stable id of the window a window tool is pinned to.
        var pinnedWindow: String?
    }

    /// The prompt for `tool`, nil for a tool without one of its own.
    func approvalPrompt(for tool: String, arguments args: AgentToolArguments) throws -> ApprovalPrompt? {
        try inputPrompt(for: tool, arguments: args) ?? layoutPrompt(for: tool, arguments: args)
            ?? sessionPrompt(for: tool, arguments: args)
    }

    /// The window `argument` names on screen, resolved as the control resolves it, for pinning.
    func pinnedWindow(_ argument: String) throws -> AgentWindowSummary {
        guard case .terminal(let state) = control.screen else { throw AgentControlError.noTerminal }
        return try VoiceMuxAppControl.resolveWindow(argument, in: state.windows)
    }

    /// Tools that send something to a pane.
    private func inputPrompt(for tool: String, arguments args: AgentToolArguments) throws -> ApprovalPrompt? {
        switch tool {
        case "type_text":
            let title = try args.bool("submit", default: false) ? "Type text and press Enter" : "Type text"
            return ApprovalPrompt(title: title, detail: try VoiceMuxToolCatalog.typedText(args))
        case "send_keys":
            _ = try VoiceMuxToolCatalog.keys(args)
            return ApprovalPrompt(title: "Send keys", detail: try args.strings("keys").joined(separator: " "))
        case "run_command":
            return ApprovalPrompt(title: "Run command", detail: try VoiceMuxToolCatalog.commandLine(args))
        case "run_shortcut":
            return try shortcutPrompt(name: try args.string("name"))
        case "tmux":
            let command = try VoiceMuxToolCatalog.tmuxCommand(args)
            if case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) {
                throw AgentControlError.failed(reason)
            }
            return ApprovalPrompt(title: "Run tmux command", detail: command)
        default:
            return nil
        }
    }

    /// A tmux alias's label is the server's to write, so the card shows what it sends, as its detail view does:
    /// every character that wouldn't show written out.
    private func shortcutPrompt(name: String) throws -> ApprovalPrompt {
        var prompt = ApprovalPrompt(title: "Run shortcut", detail: name)
        if let alias = control.tmuxAlias(forShortcut: name) {
            let action = alias.sends ? "sends" : "puts in the draft"
            prompt.escapedDetail =
                "tmux alias \(Self.escapingNonPrintables(alias.name)) \(action): \(alias.visibleSourceText)"
        }
        return prompt
    }

    /// Tools that change the panes and windows.
    private func layoutPrompt(for tool: String, arguments args: AgentToolArguments) throws -> ApprovalPrompt? {
        switch tool {
        case "new_window":
            return ApprovalPrompt(title: "Create a window", detail: try args.stringIfPresent("name") ?? "")
        case "split_pane":
            return ApprovalPrompt(title: "Split the pane", detail: try VoiceMuxToolCatalog.direction(args).rawValue)
        case "rename_window":
            let window = try pinnedWindow(try args.string("window"))
            return ApprovalPrompt(
                title: "Rename window", detail: "",
                escapedDetail: "\(Self.describeQuoted(window)) → \(Self.quoted(try args.string("name")))",
                pinnedWindow: window.id
            )
        case "close_pane":
            return ApprovalPrompt(title: "Close pane", detail: try args.string("pane"))
        case "close_window":
            let window = try pinnedWindow(try args.string("window"))
            return ApprovalPrompt(
                title: "Close window", detail: "", escapedDetail: Self.describeQuoted(window), pinnedWindow: window.id
            )
        default:
            return nil
        }
    }

    /// Tools that change settings or sessions.
    private func sessionPrompt(for tool: String, arguments args: AgentToolArguments) throws -> ApprovalPrompt? {
        switch tool {
        case "update_settings":
            let change = try VoiceMuxToolCatalog.settingsChange(args)
            let detail = [
                change.theme.map { "Theme \($0.displayName)" },
                change.fontSize.map { "Font size \(Int($0))" }
            ].compactMap { $0 }.joined(separator: ", ")
            return ApprovalPrompt(title: "Change terminal settings", detail: detail)
        case "kill_session":
            return ApprovalPrompt(title: "Kill session", detail: try args.string("session"))
        case "disconnect":
            let session = try args.stringIfPresent("session")
            return ApprovalPrompt(title: "Disconnect", detail: session ?? "The session on screen")
        default:
            return nil
        }
    }
}
