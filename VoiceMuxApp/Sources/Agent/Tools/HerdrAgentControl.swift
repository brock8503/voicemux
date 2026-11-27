import Foundation

/// The agent's tools on the Herdr session on screen, for `VoiceMuxAppControl`.
///
/// A Herdr session's windows are its tabs, named `workspace/tab`; its panes are every pane of every tab.
/// Herdr doesn't say what runs in a plain pane or whether it is idle, so panes carry no command (the
/// approval policy then treats them as no shell, so run_command always asks first) and `run_command`
/// always reports that the command may still be running. Characters typed by `send_keys` and shortcuts go to the focused pane only: Herdr
/// takes characters only as typed text, and its text input goes to the pane the user is in.
@MainActor struct HerdrAgentControl {
    let model: HerdrScreenModel
    var waiting: VoiceMuxAppControl.Waiting = .standard
    /// Whether the terminal is on screen (`VoiceMuxRootModel.terminalIsOnScreen`). Off screen, a pane that isn't
    /// drawn can't be drawn, so input to it fails at once.
    var isTerminalOnScreen: @MainActor () -> Bool = { true }

    /// Throws "Open the terminal to type." when the terminal is off screen and `paneID` isn't drawn.
    private func requireDrawable(_ paneID: String) throws {
        guard isTerminalOnScreen() || model.drawsPane(paneID) else { throw VoiceMuxAppControl.openTheTerminal }
    }

    // MARK: State

    func state(server: String, session: String) -> AgentTerminalState {
        let tabs = self.tabs
        let shownTab = model.layout?.tab?.tabID
        let paths = Dictionary(
            (model.layout?.panes ?? []).map { ($0.paneID, $0.path) }, uniquingKeysWith: { first, _ in first }
        )
        return AgentTerminalState(
            server: server,
            session: session,
            backend: .herdr,
            windows: windows,
            focusedWindow: shownTab,
            focusedPane: model.focusedPaneID,
            panes: tabs.flatMap { entry in
                entry.tab.paneIDs.map { paneID in
                    AgentPaneSummary(
                        id: paneID, window: entry.tab.id, command: nil,
                        path: paths[paneID].flatMap { $0.isEmpty ? nil : $0 },
                        active: paneID == model.focusedPaneID
                    )
                }
            }
        )
    }

    /// What `tool` acts on in this session now: its tab (window) and pane ids, a missing pane being the focused one.
    func resolveTarget(tool: String, arguments: AgentToolArguments, server: String, session: String) -> AgentActionTarget? {
        AgentActionTarget.resolve(tool: tool, arguments: arguments, on: .terminal(state(server: server, session: session)))
    }

    /// Every tab of the session, named after its workspace and itself.
    private var tabs: [(tab: HerdrSessionOutline.Tab, name: String)] {
        (model.places.outline?.workspaces ?? []).flatMap { workspace in
            workspace.tabs.map { ($0, "\(workspace.label)/\($0.label)") }
        }
    }

    var windows: [AgentWindowSummary] {
        tabs.map { AgentWindowSummary(id: $0.tab.id, index: nil, name: $0.name, active: $0.tab.id == model.layout?.tab?.tabID) }
    }

    private var bootID: String? { model.places.outline?.bootID }

    func resolvePane(_ argument: String?) throws -> String {
        guard let argument else {
            guard let pane = model.focusedPaneID else { throw AgentControlError.failed("No pane is focused. Call focus_pane first.") }
            return pane
        }
        let panes = tabs.flatMap(\.tab.paneIDs)
        guard panes.contains(argument) else {
            throw AgentControlError.notFound(kind: "pane", name: argument, hint: "Panes: \(panes.joined(separator: ", ")).")
        }
        return argument
    }

    // MARK: Navigation and topology

    func focusWindow(_ window: String) throws {
        let tab = try VoiceMuxAppControl.resolveWindow(window, in: windows)
        try check(model.reveal(.tab(tab.id), bootID: bootID), "focus window \(window)")
    }

    func focusPane(_ pane: String) throws {
        let paneID = try resolvePane(pane)
        try check(model.reveal(.pane(paneID), bootID: bootID), "focus pane \(pane)")
    }

    func setPaneZoomed(_ zoomed: Bool) throws {
        try check(model.setFocusedPaneZoomed(zoomed), zoomed ? "zoom the pane" : "unzoom the pane")
    }

    func openWorkspace(_ workspace: String) throws {
        let workspaces = model.places.outline?.workspaces ?? []
        let summaries = workspaces.map { AgentWindowSummary(id: $0.id, index: nil, name: $0.label, active: false) }
        let found: AgentWindowSummary
        do {
            found = try VoiceMuxAppControl.resolveWindow(workspace, in: summaries)
        } catch {
            throw AgentControlError.notFound(
                kind: "workspace", name: workspace,
                hint: "Workspaces: \(workspaces.map(\.label).joined(separator: ", "))."
            )
        }
        try check(model.reveal(.workspace(found.id), bootID: bootID), "open workspace \(workspace)")
    }

    func newWindow() throws {
        guard let workspaceID = model.places.outline?.focusedWorkspaceID else {
            throw AgentControlError.failed("The session is still connecting.")
        }
        try check(model.create(.tab(workspaceID: workspaceID), bootID: bootID), "create a tab")
    }

    func splitPane(_ direction: AgentSplitDirection, pane: String?) throws {
        let paneID = try resolvePane(pane)
        let creation = HerdrCreation.split(
            pane: paneID,
            workspaceID: model.places.outline?.workspace(containingPane: paneID)?.id,
            direction: direction == .right ? .right : .down
        )
        try check(model.create(creation, bootID: bootID), "split the pane")
    }

    func renameWindow(_ window: String, to name: String) throws {
        let tab = try VoiceMuxAppControl.resolveWindow(window, in: windows)
        try check(model.ask(.rename(.tab(tab.id), name: name), bootID: bootID), "rename window \(window)")
    }

    func closePane(_ pane: String) throws {
        let paneID = try resolvePane(pane)
        try check(model.ask(.close(.pane(paneID), group: false), bootID: bootID), "close pane \(pane)")
    }

    func closeWindow(_ window: String) throws {
        let tab = try VoiceMuxAppControl.resolveWindow(window, in: windows)
        try check(model.ask(.close(.tab(tab.id), group: false), bootID: bootID), "close window \(window)")
    }

    // MARK: Reading and typing

    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        let paneID = try resolvePane(pane)
        return try await read(paneID, lines: lines)
    }

    private func read(_ paneID: String, lines: Int) async throws -> AgentPaneText {
        do {
            let capture = try await model.readPaneText(paneID, lines: lines)
            return AgentPaneText(pane: paneID, text: capture.text, truncated: capture.truncated)
        } catch {
            throw AgentControlError.failed("Couldn't read pane \(paneID): \(error.localizedDescription)")
        }
    }

    func typeText(_ text: String, submit: Bool, pane: String?) async throws {
        let paneID = try resolvePane(pane)
        try requireDrawable(paneID)
        if !text.isEmpty, !(await model.sendPasteAwaitingDelivery(text, toPane: paneID)) {
            throw AgentControlError.failed("Herdr didn't take the text for pane \(paneID).")
        }
        if submit, !(await model.sendKeyAwaitingDelivery(VoiceMuxAppControl.enterPress, toPane: paneID)) {
            throw AgentControlError.failed("Herdr didn't take Enter for pane \(paneID).")
        }
    }

    func sendKeys(_ inputs: [VoiceMuxAppControl.KeyInput], pane: String?) throws {
        let paneID = try resolvePane(pane)
        try requireDrawable(paneID)
        for input in inputs {
            switch input {
            case .text(let text):
                guard paneID == model.inputPaneID else {
                    throw AgentControlError.failed("Herdr takes typed characters only in the focused pane. Call focus_pane first.")
                }
                try check(model.sendText(text), "send keys")
            case .key(let event):
                try check(model.sendKey(event, toPane: paneID), "send keys")
            }
        }
    }

    func shortcutExecutor(pane: String?) throws -> ShortcutExecutor {
        let paneID = try resolvePane(pane)
        try requireDrawable(paneID)
        guard paneID == model.inputPaneID else {
            throw AgentControlError.failed("Herdr runs shortcuts only in the focused pane. Call focus_pane first.")
        }
        let model = self.model
        return ShortcutExecutor(
            sendText: { model.sendText($0).isAccepted },
            sendKey: { model.sendKey($0, toPane: paneID).isAccepted }
        )
    }

    /// Clears the target pane's prompt with C-e then C-u (moving focus there first, since Herdr types
    /// characters only into the focused pane), types the command and Enter, then reads the pane once its
    /// output is quiet, waiting at most `waiting.commandWait(budget:)`. The pane and model are bound
    /// here, so a switch of the screen doesn't move the reads.
    func runCommand(_ command: String, pane: String?, budget: Duration) async throws -> AgentPaneText {
        // The limit runs from the call's start, the focus and typing included.
        let start = ContinuousClock.now
        let limit = waiting.commandWait(budget: budget)
        let paneID = try resolvePane(pane)
        // Checked before the reveal, so a pane on another tab isn't brought up only to fail.
        try requireDrawable(paneID)
        if paneID != model.inputPaneID {
            try check(model.reveal(.pane(paneID), bootID: bootID), "focus pane \(paneID)")
            let deadline = ContinuousClock.now + waiting.surfaceWait
            while model.inputPaneID != paneID {
                try requireDrawable(paneID)
                guard ContinuousClock.now < deadline else {
                    throw AgentControlError.failed("Pane \(paneID) isn't ready for input yet. Try again in a moment.")
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        try check(model.sendText(VoiceMuxAppControl.clearLine), "clear the prompt")
        guard await model.sendPasteAwaitingDelivery(command, toPane: paneID),
              await model.sendKeyAwaitingDelivery(VoiceMuxAppControl.enterPress, toPane: paneID)
        else { throw AgentControlError.failed("Couldn't type the command into \(paneID).") }
        // Herdr says nothing of whether a plain pane's program is done, so quiet output is all there is.
        var last: AgentPaneText?
        while ContinuousClock.now - start < limit {
            try await Task.sleep(for: waiting.pollInterval)
            guard model.isConnectionOpen else { throw VoiceMuxAppControl.sessionClosed }
            let next = try await read(paneID, lines: 60)
            if next == last { break }
            last = next
        }
        guard model.isConnectionOpen else { throw VoiceMuxAppControl.sessionClosed }
        var result = try await read(paneID, lines: 60)
        result.stillRunning = true
        result.note = VoiceMuxAppControl.stillRunningNote
        return result
    }

    // MARK: Outcomes

    private func check(_ handled: Bool, _ action: String) throws {
        guard handled else { throw AgentControlError.failed("Couldn't \(action).") }
    }

    private func check(_ result: FocusedTerminalInputSubmissionResult, _ action: String) throws {
        guard result.isAccepted else { throw AgentControlError.failed("Couldn't \(action): \(result).") }
    }
}
