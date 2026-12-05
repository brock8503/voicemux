import Combine
import Foundation
import GhosttyKit

/// The live `VoiceMuxAppControlling`: the agent's tools acting on the root model and the session on screen.
///
/// tmux topology changes (focus, zoom, new window, split, rename, close) go through the screen adapter's
/// typed actions, as the screen's own buttons do. Raw tmux commands are used only to read a pane
/// (`capture-pane`), to kill a session, to read the windows' real indexes and for the `tmux` tool.
///
/// Input to a pane other than the focused one goes straight to that pane's surface. Only the panes of the
/// window on screen have one, so typing into a pane in another window asks the agent to focus that window
/// first; `run_command`, which can wait, focuses it itself. Focus is not moved back afterwards: the user
/// sees where the command ran.
@MainActor final class VoiceMuxAppControl: VoiceMuxAppControlling {
    /// How `run_command` waits.
    struct Waiting: Equatable, Sendable {
        /// Between looks at the pane's foreground program (tmux).
        var pollInterval: Duration
        /// The longest it waits before reading the pane and saying the command may still be running;
        /// under the router's limit for run_command.
        var limit: Duration
        /// How long a pane in another window may take to take input once its window is focused.
        var surfaceWait: Duration
        /// How long the pane must sit at a shell with unchanged output before the command counts as done.
        var quietPeriod: Duration = .seconds(1)
        /// Kept back from the router's budget for typing the command and the final read.
        var reserve: Duration = .seconds(5)
        /// How long open_session waits for the session to be on screen with its windows known.
        var openWait: Duration = .seconds(10)
        /// How long open_session waits, in all, when the session needs the connection setup (a password, a host
        /// key to trust): long enough for the user to fix it, short enough to answer inside the router's limit.
        var setupWait: Duration = .seconds(110)

        /// How long run_command may wait for the command, given the router's `budget` for the whole call.
        func commandWait(budget: Duration) -> Duration {
            max(.zero, min(limit, budget - reserve))
        }

        static let standard = Waiting(pollInterval: .milliseconds(500), limit: .seconds(110), surfaceWait: .seconds(5))
    }

    static let stillRunningNote = "The command may still be running. Call read_pane to check."
    static let sessionClosed = AgentControlError.failed("The session closed while the command was running.")
    /// A dropped connection leaves the session, and the command, running in tmux.
    static let connectionDropped = AgentControlError.failed(
        "The connection dropped while the command was running. It keeps running in tmux: read the pane once the session reconnects."
    )

    private weak var model: VoiceMuxRootModel?
    private let waiting: Waiting
    private let loadShortcuts: @MainActor () async throws -> [Shortcut]
    /// The time open_session's waits are measured by; tests move it on.
    private let now: @MainActor () -> ContinuousClock.Instant

    /// The tmux session a window index cache belongs to, and its windows when it was read.
    private struct WindowIndexKey: Equatable {
        let server: SavedServer.ID
        let session: String
        let windowIDs: [TmuxWindowID]
    }
    /// tmux's real window indexes, nil when tmux couldn't be asked.
    private var windowIndexes: (key: WindowIndexKey, indexes: [TmuxWindowID: Int]?)?
    /// The newest read of the indexes; an older read that finishes late is dropped by its token.
    private var windowIndexRefresh: (token: UUID, key: WindowIndexKey, task: Task<Void, Never>)?
    /// Follows the shown tmux session's topology, so its indexes are read again when its windows change.
    /// Dropped when that session's screen model lets it go.
    private var topologyObservation: (session: ObjectIdentifier, cancellables: [AnyCancellable])?

    init(
        model: VoiceMuxRootModel,
        waiting: Waiting = .standard,
        loadShortcuts: (@MainActor () async throws -> [Shortcut])? = nil,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.model = model
        self.waiting = waiting
        self.now = now
        self.loadShortcuts = loadShortcuts ?? { [weak model] in
            try await model?.loadShortcuts() ?? []
        }
    }

    // MARK: Screen

    var screen: AgentScreenState {
        guard let shown = shownTerminal() else { return .home }
        let server = shown.session.target.server
        switch shown.runtime {
        case .tmux(let tmuxModel)?:
            return .terminal(tmuxState(shown.session, tmuxModel))
        case nil:
            return .terminal(AgentTerminalState(
                server: server.displayName,
                session: shown.session.target.workspace.sessionName,
                backend: .tmux,
                windows: [], focusedWindow: nil, focusedPane: nil, panes: []
            ))
        }
    }

    private func tmuxState(_ session: ActiveTerminalSession, _ tmuxModel: TmuxScreenModel) -> AgentTerminalState {
        let server = session.target.server
        guard let tmux = tmuxModel.session, let topology = tmux.topology else {
            return AgentTerminalState(
                server: server.displayName, session: session.target.workspace.sessionName, backend: .tmux,
                windows: [], focusedWindow: nil, focusedPane: nil, panes: []
            )
        }
        let terminal = TmuxTerminal(server: server.id, model: tmuxModel, session: tmux, topology: topology)
        let activeWindow = topology.windows.first { $0.id == topology.activeWindowID }
        return AgentTerminalState(
            server: server.displayName,
            session: topology.sessionName,
            backend: .tmux,
            windows: tmuxWindows(terminal),
            focusedWindow: activeWindow.map { Self.windowID($0.id) },
            focusedPane: activeWindow?.activePaneID.map(Self.paneID),
            panes: topology.panes.map { pane in
                AgentPaneSummary(
                    id: Self.paneID(pane.id),
                    window: Self.windowID(pane.windowID),
                    command: pane.currentCommand.isEmpty ? nil : pane.currentCommand,
                    path: pane.currentPath.isEmpty ? nil : pane.currentPath,
                    active: pane.windowID == topology.activeWindowID && pane.id == activeWindow?.activePaneID
                )
            }
        )
    }

    // MARK: Servers and sessions

    func servers() -> [AgentServerSummary] {
        guard let model else { return [] }
        return model.library.servers.map { server in
            let discovery = model.sessionDiscovery(for: server.id)
            let found = [discovery.tmux.lastSuccessfulSessions].compactMap { $0 }
            return AgentServerSummary(
                name: server.displayName,
                host: server.host,
                sessionCount: found.isEmpty ? nil : found.reduce(0) { $0 + $1.count }
            )
        }
    }

    func sessions(onServer name: String) async throws -> [AgentSessionSummary] {
        let model = try requireModel()
        let server = try resolveServer(name)
        await model.refreshSessionsAndWait(for: server.id)
        let discovery = model.sessionDiscovery(for: server.id)
        let open = Set(model.activeSessions.filter { $0.target.server.id == server.id }.map(\.target.locator))
        let tmux = discovery.tmux.sessions.map {
            AgentSessionSummary(name: $0.name, backend: "tmux", attached: open.contains(SessionLocator(backend: .tmux, name: $0.name)))
        }
        if tmux.isEmpty, discovery.notices.checkFailed || discovery.hostKeyChallenge != nil {
            throw AgentControlError.failed("Couldn't list the sessions on \(server.displayName). Ask the user to check the server in VoiceMux.")
        }
        return tmux
    }

    @discardableResult
    func openSession(server name: String, session: String) async throws -> Bool {
        let model = try requireModel()
        let server = try resolveServer(name)
        if let open = Self.match(session, in: model.activeSessions.filter { $0.target.server.id == server.id }, name: \.target.workspace.sessionName) {
            model.showActiveSession(open.id)
            return try await waitUntilShown(open.target.locator, on: server)
        }
        await model.refreshSessionsAndWait(for: server.id)
        let discovery = model.sessionDiscovery(for: server.id)
        let locator: SessionLocator
        if let found = Self.match(session, in: discovery.tmux.sessions, name: \.name) {
            locator = SessionLocator(backend: .tmux, name: found.name)
        } else {
            let names = discovery.tmux.sessions.map(\.name)
            throw AgentControlError.notFound(
                kind: "session", name: session,
                hint: names.isEmpty
                    ? "\(server.displayName) has no sessions VoiceMux can see."
                    : "Sessions on \(server.displayName): \(names.joined(separator: ", "))."
            )
        }
        await model.connectToDiscoveredSession(locator, on: server.id)
        return try await waitUntilShown(locator, on: server)
    }

    static let setupClosed = AgentControlError.failed("The user closed the connection setup.")
    static let setupTimedOut = AgentControlError.failed("Timed out waiting for the connection setup.")

    /// Waits, briefly, for the session to be on screen with its windows known, so the screen state
    /// returned lists them. False when it isn't by `waiting.openWait`.
    ///
    /// When opening it brings up the connection setup for its server (a password to enter, a host key to
    /// trust), it waits for the user instead, up to `waiting.setupWait` in all: the session shown is success;
    /// the setup closed without the session connecting, or the wait running out, fails. Once the setup has
    /// closed with the session connecting, the session gets `waiting.openWait` from then to show.
    private func waitUntilShown(_ locator: SessionLocator, on server: SavedServer) async throws -> Bool {
        let model = try requireModel()
        let start = now()
        var waitsForSetup = false
        /// When the usual wait for the session to show began: the start, or when the setup this open waited
        /// on closed with the session connecting. Nil while the setup is up.
        var openWaitStart: ContinuousClock.Instant? = start
        while true {
            if case .failed(let message) = model.state {
                throw AgentControlError.failed("Couldn't open \(locator.name): \(message)")
            }
            if let setup = model.connectionSetup {
                guard setup.mode.existingServerID == server.id else {
                    throw AgentControlError.failed("VoiceMux needs the user to fix how it signs in to \(server.displayName) before it can open \(locator.name).")
                }
                waitsForSetup = true
                openWaitStart = nil
                guard now() - start < waiting.setupWait else { throw Self.setupTimedOut }
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            if waitsForSetup, !model.activeSessions.contains(where: {
                $0.target.server.id == server.id && $0.target.locator == locator
            }) {
                throw Self.setupClosed
            }
            // The usual wait restarts once the user is done, rather than running on the setup's.
            let openWaitBegan = openWaitStart ?? now()
            openWaitStart = openWaitBegan
            if let shown = shownTerminal(), shown.session.target.server.id == server.id, shown.session.target.locator == locator {
                switch shown.runtime {
                case .tmux(let tmuxModel)?:
                    if let tmux = tmuxModel.session, let topology = tmux.topology {
                        await refreshWindowIndexes(TmuxTerminal(server: server.id, model: tmuxModel, session: tmux, topology: topology))
                        return true
                    }
                case nil:
                    break
                }
            }
            guard now() - openWaitBegan < waiting.openWait else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func switchSession(_ session: String) throws {
        let model = try requireModel()
        let shown = try requireTerminal()
        let server = shown.session.target.server
        let candidates = model.activeSessions.filter { $0.target.server.id == server.id }
        guard let open = Self.match(session, in: candidates, name: \.target.workspace.sessionName) else {
            throw AgentControlError.notFound(
                kind: "open session", name: session,
                hint: "Open sessions on \(server.displayName): \(candidates.map(\.target.workspace.sessionName).joined(separator: ", ")). Call open_session to connect to another."
            )
        }
        model.showActiveSession(open.id)
    }

    func goHome() async {
        await model?.showLibrary()
    }

    // MARK: Windows and panes

    func focusWindow(_ window: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let windowID = try resolveTmuxWindow(window, tmux)
            try check(tmux.adapter.topLevelID(forWindow: windowID).map(tmux.adapter.focusTopLevel), "focus window \(window)")
        }
    }

    func focusPane(_ pane: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            try focusTmuxPane(try resolveTmuxPane(pane, tmux), tmux)
        }
    }

    private func focusTmuxPane(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) throws {
        guard let pane = tmux.topology.panes.first(where: { $0.id == paneID }),
              let surfaceID = tmux.adapter.surfaceID(forPane: paneID)
        else { throw paneNotFound(Self.paneID(paneID), tmux) }
        if pane.windowID != tmux.topology.activeWindowID {
            try check(tmux.adapter.topLevelID(forWindow: pane.windowID).map(tmux.adapter.focusTopLevel), "focus the pane's window")
        }
        try check(tmux.adapter.focusPane(surfaceID), "focus pane \(Self.paneID(paneID))")
    }

    func setPaneZoomed(_ zoomed: Bool) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            try check(tmux.adapter.setFocusedPaneZoomed(zoomed), zoomed ? "zoom the pane" : "unzoom the pane")
        }
    }

    func newWindow(name: String?) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            guard tmux.adapter.createTopLevel(named: name).isHandled else {
                throw AgentControlError.failed("Couldn't create a window. A name must be one line without control characters.")
            }
        }
    }

    func splitPane(_ direction: AgentSplitDirection, pane: String?) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            // The adapter splits the focused pane: a pane of the window on screen is focused at once.
            if paneID != tmux.focusedPane {
                guard tmux.isInActiveWindow(paneID) else { throw otherWindow(paneID, tmux) }
                try focusTmuxPane(paneID, tmux)
            }
            let split = direction == .right ? GHOSTTY_SPLIT_DIRECTION_RIGHT : GHOSTTY_SPLIT_DIRECTION_DOWN
            try check(tmux.adapter.splitFocusedPane(split), "split the pane")
        }
    }

    func renameWindow(_ window: String, to name: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let windowID = try resolveTmuxWindow(window, tmux)
            guard let id = tmux.adapter.topLevelID(forWindow: windowID), tmux.adapter.renameTopLevel(id, to: name) else {
                throw AgentControlError.failed("Couldn't rename window \(window). A name must be one line without control characters.")
            }
        }
    }

    func closePane(_ pane: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try resolveTmuxPane(pane, tmux)
            guard let surfaceID = tmux.adapter.surfaceID(forPane: paneID) else { throw paneNotFound(pane, tmux) }
            try check(tmux.adapter.closePane(surfaceID), "close pane \(pane)")
        }
    }

    func closeWindow(_ window: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let windowID = try resolveTmuxWindow(window, tmux)
            try check(tmux.adapter.topLevelID(forWindow: windowID).map(tmux.adapter.closeTopLevel), "close window \(window)")
        }
    }

    // MARK: Reading and typing

    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            return try await capture(paneID, lines: lines, in: tmux.session, whileRunning: false)
        }
    }

    /// The last `lines` lines of `paneID`, read from `session` itself. `whileRunning` says a command
    /// is running there, so a session that went away is reported as closing under it.
    private func capture(
        _ paneID: TmuxPaneID,
        lines: Int,
        in session: TmuxTerminalSession,
        whileRunning: Bool
    ) async throws -> AgentPaneText {
        do {
            let capture = try await session.capturePane(paneID, lines: lines)
            return AgentPaneText(pane: Self.paneID(capture.paneID), text: capture.text, truncated: capture.truncated)
        } catch TmuxCommandError.sessionUnavailable where whileRunning {
            throw Self.sessionClosed
        } catch TmuxCommandError.connectionLost where whileRunning {
            throw Self.connectionDropped
        } catch TmuxCommandError.paneUnavailable {
            throw AgentControlError.failed("Pane \(Self.paneID(paneID)) is no longer in the session.")
        } catch let error as TmuxCommandError {
            throw AgentControlError.failed(error.errorDescription ?? "Couldn't read the pane.")
        }
    }

    func typeText(_ text: String, submit: Bool, pane: String?) async throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let surfaceID = try tmuxInputSurface(pane, tmux)
            let adapter = tmux.adapter
            if !text.isEmpty, !(await adapter.sendPasteAwaitingCommandCompletion(text, to: surfaceID)) {
                throw AgentControlError.failed("tmux didn't take the text.")
            }
            if submit {
                guard await adapter.sendKeyEventAwaitingCommandCompletion(Self.enterPress, to: surfaceID) else {
                    guard !text.isEmpty else { throw AgentControlError.failed("tmux didn't take Enter.") }
                    // The text is at the prompt, which tmux keeps through a reconnect: typed again, it would
                    // be there twice.
                    let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
                    throw AgentControlError.failed(
                        "Typed the text into \(Self.paneID(paneID)), but tmux didn't take Enter, so it waits at the "
                            + "prompt unsent. Send Enter with send_keys rather than typing it again."
                    )
                }
                // A release only ends the press that went through; nothing to report if it doesn't.
                _ = adapter.sendKeyEvent(Self.enterRelease, to: surfaceID)
            }
        }
    }

    func sendKeys(_ keys: [AgentKey], pane: String?) throws {
        let inputs = try keys.map(Self.input(for:))
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let surfaceID = try tmuxInputSurface(pane, tmux)
            for input in inputs {
                switch input {
                case .text(let text):
                    try check(tmux.adapter.sendInput(text, to: surfaceID), "send keys")
                case .key(let event):
                    try check(tmux.adapter.sendKeyEvent(event, to: surfaceID), "send keys")
                    _ = tmux.adapter.sendKeyEvent(Self.release(event), to: surfaceID)
                }
            }
        }
    }

    /// Clears the prompt with C-e then C-u (never Escape, which would leave modes such as vi's), types the
    /// command and Enter, then waits for the pane's foreground program to be a shell again before reading
    /// its last 60 lines. It waits at most `waiting.commandWait(budget:)`, so it answers within `budget`,
    /// the time the router has left for the call. The session and pane are bound here: switching
    /// sessions meanwhile doesn't move the reads, and the session going away fails the call.
    func runCommand(_ command: String, pane: String?, budget: Duration) async throws -> AgentPaneText {
        let deadline = ContinuousClock.now + waiting.commandWait(budget: budget)
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            let session = tmux.session
            let adapter = tmux.adapter
            let surfaceID = try await tmuxSurfaceShowing(paneID, tmux)
            try check(adapter.sendInput(Self.clearLine, to: surfaceID), "clear the prompt")
            guard await adapter.sendPasteAwaitingCommandCompletion(command, to: surfaceID) else {
                throw AgentControlError.failed("Couldn't type the command into \(Self.paneID(paneID)).")
            }
            let before = try await capture(paneID, lines: 60, in: session, whileRunning: true)
            guard await adapter.sendKeyEventAwaitingCommandCompletion(Self.enterPress, to: surfaceID) else {
                throw AgentControlError.failed("Couldn't press Enter in \(Self.paneID(paneID)).")
            }
            _ = adapter.sendKeyEvent(Self.enterRelease, to: surfaceID)
            if let done = try await waitForCompletion(paneID, in: session, before: before, deadline: deadline) {
                var output = done
                output.stillRunning = false
                return output
            }
            var output = try await capture(paneID, lines: 60, in: session, whileRunning: true)
            output.stillRunning = true
            output.note = Self.stillRunningNote
            return output
        }
    }

    /// The foreground program of `pane` (else the focused pane) asked of tmux now, nil when tmux can't
    /// say.
    func paneForegroundCommand(_ pane: String?) async -> String? {
        guard let shown = try? requireTerminal(), case .tmux(let tmux) = shown.backend,
              let paneID = try? (pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux))
        else { return nil }
        return try? await tmux.session.paneCurrentCommand(for: paneID)
    }

    /// The pane's text once the command is done, nil when `deadline` passes first. Done means the
    /// pane's output differs from `before` (taken just before Enter, so the command has started), and the
    /// pane has sat at a shell, with output unchanged, for the quiet period: two shell readings at least
    /// that far apart, with no other program between them and the same text at both.
    ///
    /// A script that runs in the foreground shell itself (`source x.sh`, a `( ... )` subshell named as
    /// the shell) and goes quiet for longer than the quiet period still looks done.
    private func waitForCompletion(
        _ paneID: TmuxPaneID,
        in session: TmuxTerminalSession,
        before: AgentPaneText,
        deadline: ContinuousClock.Instant
    ) async throws -> AgentPaneText? {
        var atShell: (since: ContinuousClock.Instant, text: AgentPaneText)?
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: waiting.pollInterval)
            let program: String
            do {
                program = try await session.paneCurrentCommand(for: paneID)
            } catch TmuxSessionController.PaneCurrentDirectoryError.paneUnavailable {
                throw AgentControlError.failed("Pane \(Self.paneID(paneID)) closed while the command was running.")
            } catch TmuxSessionController.PaneCurrentDirectoryError.sessionUnavailable {
                throw Self.sessionClosed
            } catch TmuxSessionController.PaneCurrentDirectoryError.connectionLost {
                throw Self.connectionDropped
            } catch {
                atShell = nil
                continue
            }
            guard AgentApprovalPolicy.isShell(program) else {
                atShell = nil
                continue
            }
            let now = ContinuousClock.now
            let text = try await capture(paneID, lines: 60, in: session, whileRunning: true)
            guard text != before else {
                atShell = nil
                continue
            }
            if let settled = atShell, settled.text == text {
                if now - settled.since >= waiting.quietPeriod { return text }
            } else {
                atShell = (now, text)
            }
        }
        return nil
    }

    func tmuxAlias(forShortcut name: String) -> TmuxAlias? {
        guard let model, let shown = try? requireTerminal(),
              Self.match(name, in: model.deviceShortcuts.filter { !$0.isHidden }, name: \.title) == nil
        else { return nil }
        let aliases = visibleAliases(of: shown.session.target.server.id)
        return Self.match(name, in: aliases, name: \.name) ?? Self.match(name, in: aliases, name: \.label)
    }

    /// A device shortcut by title, else an alias of the server the pane is on (the session on screen's), by
    /// name, then by label. Either runs as tapping it does; one hidden from the palette isn't run.
    func runShortcut(named name: String, pane: String?) async throws {
        let shortcuts = try await loadShortcuts().filter { !$0.isHidden }
        let shown = try requireTerminal()
        let aliases = visibleAliases(of: shown.session.target.server.id)
        let shortcut = Self.match(name, in: shortcuts, name: \.title)
        let alias = shortcut == nil
            ? Self.match(name, in: aliases, name: \.name) ?? Self.match(name, in: aliases, name: \.label)
            : nil
        guard shortcut != nil || alias != nil else {
            let names = shortcuts.prefix(30).map(\.title) + aliases.prefix(30).map { "\($0.name) (tmux): \($0.label)" }
            throw AgentControlError.notFound(
                kind: "shortcut", name: name,
                hint: names.isEmpty ? "There are no saved shortcuts." : "Shortcuts: \(names.joined(separator: ", "))."
            )
        }
        if let alias, case .insert = alias.action {
            // Putting text in the composer's draft, as a tap on the alias does, isn't wired up for the agent yet.
            // Typing the text into the pane would skip the edit the alias exists for, so the user taps it.
            throw AgentControlError.failed(
                "\(alias.name) puts text in the composer for the user to edit before sending, which the agent "
                    + "can't do. Ask the user to tap it instead of typing the text into the pane."
            )
        }
        let executor: ShortcutExecutor
        switch shown.backend {
        case .tmux(let tmux):
            let surfaceID = try tmuxInputSurface(pane, tmux)
            let adapter = tmux.adapter
            executor = ShortcutExecutor(
                sendText: { adapter.sendInput($0, to: surfaceID).isAccepted },
                sendKey: { adapter.sendKeyEvent($0, to: surfaceID).isAccepted }
            )
        }
        if let shortcut {
            guard await executor.execute(shortcut) else {
                throw AgentControlError.failed("Couldn't run the shortcut \(shortcut.title).")
            }
        } else if let alias, case .send(let steps) = alias.action {
            guard await executor.execute(steps: steps) else {
                throw AgentControlError.failed("Couldn't run the shortcut \(alias.name).")
            }
        }
    }

    /// The server's aliases not hidden from the palette on this device, by name.
    private func visibleAliases(of serverID: UUID) -> [TmuxAlias] {
        guard let model, let config = model.tmuxConfigs[serverID] else { return [] }
        let hidden = ShortcutPaletteSource.hiddenAliasNames(in: model.tmuxHiddenAliasKeys, serverID: serverID)
        return config.aliases.values.filter { !hidden.contains($0.name) }.sorted { $0.name < $1.name }
    }

    // MARK: Settings

    /// The settings on screen: this device's overrides, else the shown server's tmux options, else the defaults.
    func settings() -> TerminalSettings {
        model?.onScreenTerminalSettings ?? .default
    }

    func settingSources() -> [TerminalSettingKey: TerminalSettingSource] {
        guard let model else { return [:] }
        let tmux = model.settingsServerID.flatMap { model.tmuxConfigs[$0] }?.scalars
        return Dictionary(uniqueKeysWithValues: TerminalSettingKey.allCases.map {
            ($0, TerminalSettingsResolver.source(of: $0, device: model.terminalSettings, tmux: tmux))
        })
    }

    /// The agent's change is this device's own choice, so it wins over the server's tmux options.
    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async {
        await model?.setTerminalSettingOverride { settings in
            if let theme { settings.theme = theme }
            if let fontSize { settings.fontSize = fontSize }
        }
    }

    // MARK: Sessions

    func killSession(_ session: String) async throws {
        let model = try requireModel()
        let shown = try requireTerminal()
        let tmux = shown.backend.tmux
        let argument = session.trimmingCharacters(in: .whitespaces)
        var name = argument
        // An exact name wins; only a name no session has exactly falls back to the shown session in any case.
        let known = Set(model.sessionDiscovery(for: shown.session.target.server.id).tmux.sessions.map(\.name))
            .union([tmux.topology.sessionName])
        var isShown = argument == tmux.topology.sessionName
            || (!known.contains(argument) && argument.caseInsensitiveCompare(tmux.topology.sessionName) == .orderedSame)
        if argument.hasPrefix("$") {
            // A session id: only the session on screen's own is known here.
            guard (try? await tmux.session.currentSessionID()) == argument else {
                throw AgentControlError.notFound(
                    kind: "session", name: argument,
                    hint: "\(argument) isn't the session on screen. Use the session's name from list_sessions."
                )
            }
            isShown = true
        }
        if isShown { name = tmux.topology.sessionName }
        do {
            try await tmux.session.killSession(named: name)
        } catch TmuxCommandError.sessionUnavailable where isShown {
            // tmux ends this client's attachment before it answers a kill of its own session.
        } catch TmuxCommandError.commandFailed(let message) {
            throw AgentControlError.failed(message.isEmpty ? "tmux couldn't kill \(argument)." : message)
        } catch let error as TmuxCommandError {
            throw AgentControlError.failed(error.errorDescription ?? "tmux couldn't kill \(argument).")
        }
        if isShown, model.activeSessions.contains(where: { $0.id == shown.session.id }) {
            model.disconnectActiveSession(shown.session.id)
        }
    }

    func disconnect(_ session: String?) async throws {
        let model = try requireModel()
        guard let session else {
            model.disconnectActiveSession(try requireTerminal().session.id)
            return
        }
        // The session on screen's server first, then any other.
        let shownServer = shownTerminal()?.session.target.server.id
        let ordered = model.activeSessions.filter { $0.target.server.id == shownServer }
            + model.activeSessions.filter { $0.target.server.id != shownServer }
        guard let open = Self.match(session, in: ordered, name: \.target.workspace.sessionName) else {
            throw AgentControlError.notFound(
                kind: "open session", name: session,
                hint: ordered.isEmpty
                    ? "No session is open."
                    : "Open sessions: \(ordered.map(\.target.workspace.sessionName).joined(separator: ", "))."
            )
        }
        model.disconnectActiveSession(open.id)
    }

    func tmux(_ args: String) async throws -> String {
        let tmux = try requireTerminal().backend.tmux
        // The command may have moved or renumbered windows; their indexes are read again after it.
        defer {
            windowIndexes = nil
            startWindowIndexRefresh(tmux)
        }
        do {
            return try await tmux.session.runTmuxCommand(args)
        } catch let error as TmuxCommandError {
            throw AgentControlError.failed(error.errorDescription ?? "tmux refused the command.")
        }
    }

    func resolveTarget(tool: String, arguments: AgentToolArguments) -> AgentActionTarget? {
        return AgentActionTarget.resolve(tool: tool, arguments: arguments, on: screen)
    }

    // MARK: The terminal on screen

    private struct TmuxTerminal {
        let server: SavedServer.ID
        let model: TmuxScreenModel
        let session: TmuxTerminalSession
        let topology: TmuxSessionController.TopologySnapshot
        var adapter: TmuxTerminalScreenAdapter { model.terminalScreenAdapter }

        var focusedPane: TmuxPaneID? {
            topology.windows.first { $0.id == topology.activeWindowID }?.activePaneID
        }

        var indexKey: WindowIndexKey {
            WindowIndexKey(server: server, session: topology.sessionName, windowIDs: topology.windows.map(\.id))
        }

        func isInActiveWindow(_ paneID: TmuxPaneID) -> Bool {
            topology.panes.contains { $0.id == paneID && $0.windowID == topology.activeWindowID }
        }
    }

    private enum Backend {
        case tmux(TmuxTerminal)

        var tmux: TmuxTerminal {
            switch self {
            case .tmux(let terminal): terminal
            }
        }
    }

    private struct ShownTerminal {
        let session: ActiveTerminalSession
        let backend: Backend
    }

    private func requireModel() throws -> VoiceMuxRootModel {
        guard let model else { throw AgentControlError.failed("VoiceMux isn't ready.") }
        return model
    }

    private func shownTerminal() -> (session: ActiveTerminalSession, runtime: TerminalRuntime?)? {
        guard let model, case .terminal(let id) = model.state,
              let session = model.activeSessions.first(where: { $0.id == id })
        else { return nil }
        return (session, model.hasTerminalRuntime(for: session) ? model.terminalRuntime(for: session) : nil)
    }

    private func requireTerminal() throws -> ShownTerminal {
        guard let shown = shownTerminal() else { throw AgentControlError.noTerminal }
        switch shown.runtime {
        case .tmux(let tmuxModel)?:
            guard let session = tmuxModel.session, let topology = session.topology else {
                throw AgentControlError.failed("The session is still connecting. Try again in a moment.")
            }
            let terminal = TmuxTerminal(server: shown.session.target.server.id, model: tmuxModel, session: session, topology: topology)
            return ShownTerminal(session: shown.session, backend: .tmux(terminal))
        case nil:
            throw AgentControlError.failed("The session is still connecting. Try again in a moment.")
        }
    }

    // MARK: tmux window indexes

    /// The windows' real indexes when they were read for exactly these windows; otherwise nil while
    /// they are read again.
    private func cachedWindowIndexes(_ tmux: TmuxTerminal) -> [TmuxWindowID: Int]? {
        observeTopology(tmux)
        let key = tmux.indexKey
        if let cached = windowIndexes, cached.key == key { return cached.indexes }
        if windowIndexRefresh?.key != key { startWindowIndexRefresh(tmux) }
        return nil
    }

    private func startWindowIndexRefresh(_ tmux: TmuxTerminal) {
        let key = tmux.indexKey
        let token = UUID()
        let task = Task { @MainActor [weak self, weak session = tmux.session] in
            guard let session else { return }
            let indexes = try? await session.windowIndexes()
            guard let self, self.windowIndexRefresh?.token == token else { return }
            self.windowIndexes = (key, indexes)
            self.windowIndexRefresh = nil
            // The terminal names window tabs by index for the agent's highlights.
            self.model?.agentHighlights.screenChanged()
        }
        windowIndexRefresh = (token, key, task)
    }

    private func refreshWindowIndexes(_ tmux: TmuxTerminal) async {
        observeTopology(tmux)
        let key = tmux.indexKey
        if let cached = windowIndexes, cached.key == key { return }
        if windowIndexRefresh?.key != key { startWindowIndexRefresh(tmux) }
        await windowIndexRefresh?.task.value
    }

    /// Reads the indexes again whenever the shown session's windows change.
    private func observeTopology(_ tmux: TmuxTerminal) {
        let identity = ObjectIdentifier(tmux.session)
        guard topologyObservation?.session != identity else { return }
        let server = tmux.server
        let topology = tmux.session.$topology
            .compactMap { $0 }
            .sink { [weak self, weak model = tmux.model, weak session = tmux.session] topology in
                guard let self, let model, let session, model.session === session else { return }
                let terminal = TmuxTerminal(server: server, model: model, session: session, topology: topology)
                guard self.windowIndexes?.key != terminal.indexKey, self.windowIndexRefresh?.key != terminal.indexKey else { return }
                self.startWindowIndexRefresh(terminal)
            }
        // The screen model lets its session go when it stops; the observation goes with it.
        let shutdown = tmux.model.$session
            .sink { [weak self, weak session = tmux.session] current in
                guard let self, current !== session, self.topologyObservation?.session == identity else { return }
                self.topologyObservation = nil
            }
        topologyObservation = (identity, [topology, shutdown])
    }

    // MARK: tmux windows and panes

    private func tmuxWindows(_ tmux: TmuxTerminal) -> [AgentWindowSummary] {
        let indexes = cachedWindowIndexes(tmux)
        return tmux.topology.windows.map {
            AgentWindowSummary(id: Self.windowID($0.id), index: indexes?[$0.id], name: $0.name, active: $0.id == tmux.topology.activeWindowID)
        }
    }

    private func resolveTmuxWindow(_ argument: String, _ tmux: TmuxTerminal) throws -> TmuxWindowID {
        let window = try Self.resolveWindow(argument, in: tmuxWindows(tmux))
        guard let raw = UInt64(window.id.dropFirst()) else { throw AgentControlError.failed("Unexpected window id \(window.id).") }
        return TmuxWindowID(raw)
    }

    private func resolveTmuxPane(_ argument: String, _ tmux: TmuxTerminal) throws -> TmuxPaneID {
        let trimmed = argument.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasPrefix("%") ? trimmed.dropFirst() : Substring(trimmed)
        guard let raw = UInt64(digits), tmux.topology.panes.contains(where: { $0.id.rawValue == raw }) else {
            throw paneNotFound(argument, tmux)
        }
        return TmuxPaneID(raw)
    }

    private func focusedTmuxPane(_ tmux: TmuxTerminal) throws -> TmuxPaneID {
        guard let pane = tmux.focusedPane else { throw AgentControlError.failed("No pane is focused. Call focus_pane first.") }
        return pane
    }

    private func paneNotFound(_ pane: String, _ tmux: TmuxTerminal) -> AgentControlError {
        .notFound(kind: "pane", name: pane, hint: "Panes: \(tmux.topology.panes.map { Self.paneID($0.id) }.joined(separator: ", ")).")
    }

    private func otherWindow(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) -> AgentControlError {
        let window = tmux.topology.panes.first { $0.id == paneID }.map { Self.windowID($0.windowID) } ?? "another window"
        return .failed("Pane \(Self.paneID(paneID)) is in window \(window), which isn't on screen. Call focus_window first.")
    }

    /// The surface of `pane` (else the focused pane), which must be in the window on screen.
    private func tmuxInputSurface(_ pane: String?, _ tmux: TmuxTerminal) throws -> UUID {
        let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
        guard tmux.isInActiveWindow(paneID) else { throw otherWindow(paneID, tmux) }
        guard let surfaceID = tmux.adapter.inputSurfaceID(forPane: paneID) else { throw notReadyForInput(paneID) }
        return surfaceID
    }

    /// The surface of `paneID`, focusing its window first when it is in another one and waiting for the
    /// surface to come up. Off screen (backgrounded, or under the voice screen) a pane whose renderer hasn't
    /// drawn can't draw its first frame, so that fails at once rather than waiting.
    private func tmuxSurfaceShowing(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async throws -> UUID {
        if !tmux.isInActiveWindow(paneID), let pane = tmux.topology.panes.first(where: { $0.id == paneID }) {
            try check(tmux.adapter.topLevelID(forWindow: pane.windowID).map(tmux.adapter.focusTopLevel), "focus the pane's window")
        }
        let deadline = ContinuousClock.now + waiting.surfaceWait
        while true {
            if let surfaceID = tmux.adapter.inputSurfaceID(forPane: paneID) { return surfaceID }
            let canNeverDraw = model?.terminalIsOnScreen == false
                && tmux.session.surfacesByPaneID[paneID]?.renderer.inputControlSurface == nil
            guard ContinuousClock.now < deadline, !canNeverDraw else { throw notReadyForInput(paneID) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Why `paneID` takes no input. Its renderer draws only on screen, so off screen the user has to show it.
    private func notReadyForInput(_ paneID: TmuxPaneID) -> AgentControlError {
        if model?.terminalIsOnScreen == false { return Self.openTheTerminal }
        return .failed("Pane \(Self.paneID(paneID)) isn't ready for input yet. Try again in a moment.")
    }

    static let openTheTerminal = AgentControlError.failed("Open the terminal to type.")

    // MARK: Resolution

    /// The window `argument` names: its id, else its real tmux index, else its name (case-insensitive),
    /// else the one window whose name starts with it.
    static func resolveWindow(_ argument: String, in windows: [AgentWindowSummary]) throws -> AgentWindowSummary {
        let trimmed = argument.trimmingCharacters(in: .whitespaces)
        if let window = windows.first(where: { $0.id == trimmed }) { return window }
        if let index = Int(trimmed), let window = windows.first(where: { $0.index == index }) { return window }
        let lowered = trimmed.lowercased()
        let named = windows.filter { $0.name.lowercased() == lowered }
        if named.count == 1 { return named[0] }
        let candidates = named.isEmpty && !lowered.isEmpty ? windows.filter { $0.name.lowercased().hasPrefix(lowered) } : named
        if candidates.count == 1 { return candidates[0] }
        if candidates.count > 1 {
            throw AgentControlError.notFound(
                kind: "window", name: argument,
                hint: "More than one window matches: \(candidates.map(describe).joined(separator: ", ")). Use the window's index or id."
            )
        }
        throw AgentControlError.notFound(
            kind: "window", name: argument,
            hint: windows.isEmpty ? "The session has no windows." : "Windows: \(windows.map(describe).joined(separator: ", "))."
        )
    }

    /// `<index> <name> (<id>)`, the index left out when unknown.
    static func describe(_ window: AgentWindowSummary) -> String {
        [window.index.map(String.init), window.name, "(\(window.id))"].compactMap { $0 }.joined(separator: " ")
    }

    /// The server named `name`, case-insensitively.
    private func resolveServer(_ name: String) throws -> SavedServer {
        let servers = try requireModel().library.servers
        if let server = Self.match(name, in: servers, name: \.displayName) { return server }
        throw AgentControlError.notFound(
            kind: "server", name: name,
            hint: servers.isEmpty ? "There are no saved servers." : "Saved servers: \(servers.map(\.displayName).joined(separator: ", "))."
        )
    }

    /// The element named exactly `name`, else the only one named so ignoring case (`AgentNameMatch`).
    private static func match<Element>(_ name: String, in elements: [Element], name key: KeyPath<Element, String>) -> Element? {
        AgentNameMatch.match(name, in: elements, name: key)
    }

    static func windowID(_ id: TmuxWindowID) -> String { "@\(id.rawValue)" }
    static func paneID(_ id: TmuxPaneID) -> String { "%\(id.rawValue)" }

    // MARK: Outcomes

    private func check(_ outcome: GhosttyTerminalActionOutcome?, _ action: String) throws {
        guard outcome?.isHandled == true else { throw AgentControlError.failed("Couldn't \(action).") }
    }

    private func check(_ result: FocusedTerminalInputSubmissionResult, _ action: String) throws {
        guard result.isAccepted else { throw AgentControlError.failed("Couldn't \(action): \(result).") }
    }

    // MARK: Keys

    /// Ctrl+E then Ctrl+U: to the end of the line, then delete back to its start, which clears the
    /// line a shell prompt holds wherever the cursor was.
    static let clearLine = "\u{05}\u{15}"
    static let enterPress = GhosttySurfaceKeyEvent(action: .press, keyCode: .enter)
    static let enterRelease = GhosttySurfaceKeyEvent(action: .release, keyCode: .enter)

    enum KeyInput: Equatable {
        case text(String)
        case key(GhosttySurfaceKeyEvent)
    }

    /// What `key` sends, as `ShortcutExecutor` sends a shortcut: a character is typed (a control
    /// character for `C-`, after Escape for `M-`), a named key is a key event with its modifiers.
    static func input(for key: AgentKey) throws -> KeyInput {
        var mods: GhosttySurfaceKeyEvent.Mods = []
        if key.control { mods.insert(.ctrl) }
        if key.meta { mods.insert(.alt) }
        if key.shift { mods.insert(.shift) }
        let code: GhosttySurfaceKeyEvent.KeyCode
        switch key.base {
        case .character(let character):
            var text = String(character)
            if key.control {
                guard let control = GhosttyModifierState.controlText(for: text) else {
                    throw AgentControlError.failed("C-\(character) has no control character.")
                }
                text = control
            }
            return .text(key.meta ? "\u{1B}" + text : text)
        case .enter: code = .enter
        case .escape: code = .escape
        case .tab: code = .tab
        case .backTab:
            code = .tab
            mods.insert(.shift)
        case .backspace: code = .backspace
        case .up: code = .arrowUp
        case .down: code = .arrowDown
        case .left: code = .arrowLeft
        case .right: code = .arrowRight
        case .home: code = .home
        case .end: code = .end
        case .pageUp: code = .pageUp
        case .pageDown: code = .pageDown
        case .delete: code = .delete
        case .insert: code = .insert
        case .function(let number):
            guard (1...12).contains(number) else { throw AgentControlError.failed("F\(number) isn't a key.") }
            code = GhosttySurfaceKeyEvent.KeyCode.functionKeys[number - 1]
        }
        return .key(GhosttySurfaceKeyEvent(action: .press, keyCode: code, mods: mods))
    }

    private static func release(_ event: GhosttySurfaceKeyEvent) -> GhosttySurfaceKeyEvent {
        GhosttySurfaceKeyEvent(action: .release, keyCode: event.keyCode, mods: event.mods)
    }
}
