import Foundation
import GhosttyKit

/// The live `RemuxAppControlling`: the agent's tools acting on the root model and the session on screen.
///
/// tmux topology changes (focus, zoom, new window, split, rename, close) go through the screen adapter's
/// typed actions, as the screen's own buttons do. Raw tmux commands are used only to read a pane
/// (`capture-pane`), to kill a session, to read the windows' real indexes and for the `tmux` tool.
///
/// Input to a pane other than the focused one goes straight to that pane's surface. Only the panes of the
/// window on screen have one, so typing into a pane in another window asks the agent to focus that window
/// first; `run_command`, which can wait, focuses it itself. Focus is not moved back afterwards: the user
/// sees where the command ran.
///
/// Herdr sessions take the shared tools where Herdr has an equivalent; the router refuses tmux-only ones.
/// A Herdr session's windows are its tabs, named `workspace/tab`.
@MainActor final class RemuxAppControl: RemuxAppControlling {
    /// How `run_command` waits for a command's output to settle before reading it.
    struct Settling: Equatable, Sendable {
        /// The wait before the first look.
        var firstLook: Duration
        /// The wait between looks; output that is the same twice running has settled.
        var interval: Duration
        /// The longest it waits; then it returns what the pane shows.
        var limit: Duration
        /// How long a pane in another window may take to get a surface after its window is focused.
        var surfaceWait: Duration

        static let standard = Settling(
            firstLook: .milliseconds(300), interval: .milliseconds(500), limit: .seconds(30), surfaceWait: .seconds(5)
        )
    }

    private weak var model: RemuxRootModel?
    private let settling: Settling
    private let loadShortcuts: @MainActor () async throws -> [Shortcut]

    /// tmux's real window indexes for a session's windows, refreshed when its windows change.
    private struct WindowIndexes {
        let session: ObjectIdentifier
        let windowIDs: [TmuxWindowID]
        /// Nil when tmux couldn't be asked.
        let indexes: [TmuxWindowID: Int]?
    }
    private var windowIndexes: WindowIndexes?
    private var windowIndexRefresh: (key: [TmuxWindowID], task: Task<Void, Never>)?

    init(
        model: RemuxRootModel,
        settling: Settling = .standard,
        loadShortcuts: (@MainActor () async throws -> [Shortcut])? = nil
    ) {
        self.model = model
        self.settling = settling
        self.loadShortcuts = loadShortcuts ?? { [weak model] in
            try await model?.loadShortcuts() ?? []
        }
    }

    // MARK: Screen

    var screen: AgentScreenState {
        guard let shown = shownTerminal() else { return .home }
        switch shown.runtime {
        case .tmux(let tmuxModel)?:
            return .terminal(tmuxState(shown.session, tmuxModel))
        case .herdr(let herdrModel)?:
            return .terminal(herdrState(shown.session, herdrModel))
        case nil:
            return .terminal(AgentTerminalState(
                server: shown.session.target.server.displayName,
                session: shown.session.target.workspace.sessionName,
                backend: shown.session.target.workspace.backend == .herdr ? .herdr : .tmux,
                windows: [], focusedWindow: nil, focusedPane: nil, panes: []
            ))
        }
    }

    private func tmuxState(_ session: ActiveTerminalSession, _ tmuxModel: TmuxScreenModel) -> AgentTerminalState {
        let server = session.target.server.displayName
        guard let tmux = tmuxModel.session, let topology = tmux.topology else {
            return AgentTerminalState(
                server: server, session: session.target.workspace.sessionName, backend: .tmux,
                windows: [], focusedWindow: nil, focusedPane: nil, panes: []
            )
        }
        let indexes = cachedWindowIndexes(for: tmux, topology: topology)
        let activeWindow = topology.windows.first { $0.id == topology.activeWindowID }
        return AgentTerminalState(
            server: server,
            session: topology.sessionName,
            backend: .tmux,
            windows: topology.windows.map {
                AgentWindowSummary(
                    id: Self.windowID($0.id), index: indexes?[$0.id], name: $0.name,
                    active: $0.id == topology.activeWindowID
                )
            },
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

    private func herdrState(_ session: ActiveTerminalSession, _ herdr: HerdrScreenModel) -> AgentTerminalState {
        let tabs = Self.herdrTabs(herdr)
        let shownTab = herdr.layout?.tab?.tabID
        let paths = Dictionary(
            (herdr.layout?.panes ?? []).map { ($0.paneID, $0.path) }, uniquingKeysWith: { first, _ in first }
        )
        return AgentTerminalState(
            server: session.target.server.displayName,
            session: session.target.workspace.sessionName,
            backend: .herdr,
            windows: tabs.map { AgentWindowSummary(id: $0.tab.id, index: nil, name: $0.name, active: $0.tab.id == shownTab) },
            focusedWindow: shownTab,
            focusedPane: herdr.focusedPaneID,
            panes: tabs.flatMap { entry in
                entry.tab.paneIDs.map { paneID in
                    // Herdr doesn't say what runs in a pane, so the approval policy treats it as no shell.
                    AgentPaneSummary(
                        id: paneID, window: entry.tab.id, command: nil,
                        path: paths[paneID].flatMap { $0.isEmpty ? nil : $0 },
                        active: paneID == herdr.focusedPaneID
                    )
                }
            }
        )
    }

    /// Every tab of the session, named after its workspace and itself.
    private static func herdrTabs(_ herdr: HerdrScreenModel) -> [(tab: HerdrSessionOutline.Tab, name: String)] {
        (herdr.places.outline?.workspaces ?? []).flatMap { workspace in
            workspace.tabs.map { ($0, "\(workspace.label)/\($0.label)") }
        }
    }

    // MARK: Servers and sessions

    func servers() -> [AgentServerSummary] {
        guard let model else { return [] }
        return model.library.servers.map { server in
            let discovery = model.sessionDiscovery(for: server.id)
            let found = [discovery.tmux.lastSuccessfulSessions, discovery.herdr.lastSuccessfulSessions].compactMap { $0 }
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
        let herdr = discovery.herdr.sessions.filter { $0.unavailableReason == nil }.map {
            AgentSessionSummary(name: $0.name, backend: "herdr", attached: open.contains(SessionLocator(backend: .herdr, name: $0.name)))
        }
        if tmux.isEmpty, herdr.isEmpty, discovery.notices.checkFailed || discovery.hostKeyChallenge != nil {
            throw AgentControlError.failed("Couldn't list the sessions on \(server.displayName). Ask the user to check the server in Remux.")
        }
        return tmux + herdr
    }

    func openSession(server name: String, session: String) async throws {
        let model = try requireModel()
        let server = try resolveServer(name)
        if let open = Self.match(session, in: model.activeSessions.filter { $0.target.server.id == server.id }, name: \.target.workspace.sessionName) {
            model.showActiveSession(open.id)
            try await waitUntilShown(open.target.locator, on: server)
            return
        }
        await model.refreshSessionsAndWait(for: server.id)
        let discovery = model.sessionDiscovery(for: server.id)
        let locator: SessionLocator
        if let found = Self.match(session, in: discovery.tmux.sessions, name: \.name) {
            locator = SessionLocator(backend: .tmux, name: found.name)
        } else if let found = Self.match(session, in: discovery.herdr.sessions.filter { $0.unavailableReason == nil }, name: \.name) {
            locator = SessionLocator(backend: .herdr, name: found.name)
        } else {
            let names = discovery.tmux.sessions.map(\.name) + discovery.herdr.sessions.map(\.name)
            throw AgentControlError.notFound(
                kind: "session", name: session,
                hint: names.isEmpty
                    ? "\(server.displayName) has no sessions Remux can see."
                    : "Sessions on \(server.displayName): \(names.joined(separator: ", "))."
            )
        }
        await model.connectToDiscoveredSession(locator, on: server.id)
        try await waitUntilShown(locator, on: server)
    }

    /// Waits, briefly, for the session to be on screen with its windows known, so the screen state
    /// returned lists them.
    private func waitUntilShown(_ locator: SessionLocator, on server: SavedServer) async throws {
        let model = try requireModel()
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            if case .failed(let message) = model.state {
                throw AgentControlError.failed("Couldn't open \(locator.name): \(message)")
            }
            if model.connectionSetup != nil {
                throw AgentControlError.failed("Remux needs the user to fix how it signs in to \(server.displayName) before it can open \(locator.name).")
            }
            if let shown = shownTerminal(), shown.session.target.server.id == server.id, shown.session.target.locator == locator {
                switch shown.runtime {
                case .tmux(let tmuxModel)?:
                    if let tmux = tmuxModel.session, let topology = tmux.topology {
                        await refreshWindowIndexes(for: tmux, topology: topology)
                        return
                    }
                case .herdr(let herdr)?:
                    if herdr.layout != nil { return }
                case nil:
                    break
                }
            }
            guard ContinuousClock.now < deadline else { return }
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
        case .herdr(let herdr):
            let tab = try Self.resolveWindow(window, in: herdrWindows(herdr))
            try check(herdr.reveal(.tab(tab.id), bootID: herdr.places.outline?.bootID), "focus window \(window)")
        }
    }

    func focusPane(_ pane: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try resolveTmuxPane(pane, tmux)
            try focusTmuxPane(paneID, tmux)
        case .herdr(let herdr):
            let paneID = try resolveHerdrPane(pane, herdr)
            try check(herdr.reveal(.pane(paneID), bootID: herdr.places.outline?.bootID), "focus pane \(pane)")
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
        case .herdr(let herdr):
            try check(herdr.setFocusedPaneZoomed(zoomed), zoomed ? "zoom the pane" : "unzoom the pane")
        }
    }

    func openHerdrWorkspace(_ workspace: String) throws {
        let model = try requireModel()
        let shown = try requireTerminal()
        guard case .herdr(let herdr) = shown.backend else {
            throw AgentControlError.failed("open_herdr_workspace works in a herdr session. Call open_session for tmux sessions.")
        }
        let workspaces = herdr.places.outline?.workspaces ?? []
        let summaries = workspaces.map { AgentWindowSummary(id: $0.id, index: nil, name: $0.label, active: false) }
        let found: AgentWindowSummary
        do {
            found = try Self.resolveWindow(workspace, in: summaries)
        } catch {
            throw AgentControlError.notFound(
                kind: "workspace", name: workspace,
                hint: "Workspaces: \(workspaces.map(\.label).joined(separator: ", "))."
            )
        }
        guard let bootID = herdr.places.outline?.bootID else { throw AgentControlError.failed("The session is still connecting.") }
        model.openHerdrWorkspace(found.id, bootID: bootID, in: shown.session.id)
    }

    func newWindow(name: String?) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            if let name, name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                throw AgentControlError.failed("A window name can't contain control characters.")
            }
            try check(tmux.adapter.createTopLevel(named: name), "create a window")
        case .herdr(let herdr):
            guard let workspaceID = herdr.places.outline?.focusedWorkspaceID else {
                throw AgentControlError.failed("The session is still connecting.")
            }
            try check(herdr.create(.tab(workspaceID: workspaceID), bootID: herdr.places.outline?.bootID), "create a tab")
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
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            let creation = HerdrCreation.split(
                pane: paneID,
                workspaceID: herdr.places.outline?.workspace(containingPane: paneID)?.id,
                direction: direction == .right ? .right : .down
            )
            try check(herdr.create(creation, bootID: herdr.places.outline?.bootID), "split the pane")
        }
    }

    func renameWindow(_ window: String, to name: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let windowID = try resolveTmuxWindow(window, tmux)
            guard let id = tmux.adapter.topLevelID(forWindow: windowID), tmux.adapter.renameTopLevel(id, to: name) else {
                throw AgentControlError.failed("Couldn't rename window \(window). A name must be one line without control characters.")
            }
        case .herdr(let herdr):
            let tab = try Self.resolveWindow(window, in: herdrWindows(herdr))
            try check(herdr.ask(.rename(.tab(tab.id), name: name), bootID: herdr.places.outline?.bootID), "rename window \(window)")
        }
    }

    func closePane(_ pane: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try resolveTmuxPane(pane, tmux)
            guard let surfaceID = tmux.adapter.surfaceID(forPane: paneID) else { throw paneNotFound(pane, tmux) }
            try check(tmux.adapter.closePane(surfaceID), "close pane \(pane)")
        case .herdr(let herdr):
            let paneID = try resolveHerdrPane(pane, herdr)
            try check(herdr.ask(.close(.pane(paneID), group: false), bootID: herdr.places.outline?.bootID), "close pane \(pane)")
        }
    }

    func closeWindow(_ window: String) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let windowID = try resolveTmuxWindow(window, tmux)
            try check(tmux.adapter.topLevelID(forWindow: windowID).map(tmux.adapter.closeTopLevel), "close window \(window)")
        case .herdr(let herdr):
            let tab = try Self.resolveWindow(window, in: herdrWindows(herdr))
            try check(herdr.ask(.close(.tab(tab.id), group: false), bootID: herdr.places.outline?.bootID), "close window \(window)")
        }
    }

    // MARK: Reading and typing

    func readPane(_ pane: String?, lines: Int) async throws -> AgentPaneText {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            do {
                let capture = try await tmux.session.capturePane(paneID, lines: lines)
                return AgentPaneText(pane: Self.paneID(capture.paneID), text: capture.text, truncated: capture.truncated)
            } catch TmuxCommandError.paneUnavailable {
                throw paneNotFound(Self.paneID(paneID), tmux)
            } catch let error as TmuxCommandError {
                throw AgentControlError.failed(error.errorDescription ?? "Couldn't read the pane.")
            }
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            do {
                let capture = try await herdr.readPaneText(paneID, lines: lines)
                return AgentPaneText(pane: paneID, text: capture.text, truncated: capture.truncated)
            } catch {
                throw AgentControlError.failed("Couldn't read pane \(paneID): \(error.localizedDescription)")
            }
        }
    }

    func typeText(_ text: String, submit: Bool, pane: String?) throws {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let surfaceID = try tmuxInputSurface(pane, tmux)
            if !text.isEmpty {
                try check(tmux.adapter.sendPaste(text, to: surfaceID), "type into the pane")
            }
            if submit {
                try check(tmux.adapter.sendKeyEvent(Self.enterPress, to: surfaceID), "press Enter")
                tmux.adapter.sendKeyEvent(Self.enterRelease, to: surfaceID)
            }
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            // Herdr delivers to a pane that isn't focused only through its awaiting calls.
            Task { @MainActor in
                if !text.isEmpty, !(await herdr.sendPasteAwaitingDelivery(text, toPane: paneID)) { return }
                if submit { _ = await herdr.sendKeyAwaitingDelivery(Self.enterPress, toPane: paneID) }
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
                    tmux.adapter.sendKeyEvent(Self.release(event), to: surfaceID)
                }
            }
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            for input in inputs {
                switch input {
                case .text(let text):
                    guard paneID == herdr.inputPaneID else {
                        throw AgentControlError.failed("Herdr takes typed characters only in the focused pane. Call focus_pane first.")
                    }
                    try check(herdr.sendText(text), "send keys")
                case .key(let event):
                    try check(herdr.sendKey(event, toPane: paneID), "send keys")
                }
            }
        }
    }

    func runCommand(_ command: String, pane: String?) async throws -> AgentPaneText {
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let paneID = try pane.map { try resolveTmuxPane($0, tmux) } ?? focusedTmuxPane(tmux)
            let surfaceID = try await tmuxSurfaceShowing(paneID, tmux)
            // C-u clears what the prompt holds. Escape isn't sent: it would leave modes such as vi's.
            try check(tmux.adapter.sendInput(Self.clearLine, to: surfaceID), "clear the prompt")
            guard await tmux.adapter.sendPasteAwaitingCommandCompletion(command, to: surfaceID) else {
                throw AgentControlError.failed("Couldn't type the command into \(Self.paneID(paneID)).")
            }
            guard await tmux.adapter.sendKeyEventAwaitingCommandCompletion(Self.enterPress, to: surfaceID) else {
                throw AgentControlError.failed("Couldn't press Enter in \(Self.paneID(paneID)).")
            }
            tmux.adapter.sendKeyEvent(Self.enterRelease, to: surfaceID)
            return try await settledText(of: Self.paneID(paneID))
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            if paneID == herdr.inputPaneID { _ = herdr.sendText(Self.clearLine) }
            guard await herdr.sendPasteAwaitingDelivery(command, toPane: paneID),
                  await herdr.sendKeyAwaitingDelivery(Self.enterPress, toPane: paneID)
            else { throw AgentControlError.failed("Couldn't type the command into \(paneID).") }
            return try await settledText(of: paneID)
        }
    }

    /// The pane's last 60 lines once two looks in a row agree, or at the limit.
    private func settledText(of pane: String) async throws -> AgentPaneText {
        try await Task.sleep(for: settling.firstLook)
        var last = try await readPane(pane, lines: 60)
        let deadline = ContinuousClock.now + settling.limit
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: settling.interval)
            let next = try await readPane(pane, lines: 60)
            if next == last { return next }
            last = next
        }
        return last
    }

    func runShortcut(named name: String, pane: String?) async throws {
        let shortcuts = try await loadShortcuts().filter { !$0.isHidden }
        guard let shortcut = Self.match(name, in: shortcuts, name: \.title) else {
            throw AgentControlError.notFound(
                kind: "shortcut", name: name,
                hint: shortcuts.isEmpty ? "There are no saved shortcuts." : "Shortcuts: \(shortcuts.prefix(30).map(\.title).joined(separator: ", "))."
            )
        }
        let executor: ShortcutExecutor
        switch try requireTerminal().backend {
        case .tmux(let tmux):
            let surfaceID = try tmuxInputSurface(pane, tmux)
            let adapter = tmux.adapter
            executor = ShortcutExecutor(
                sendText: { adapter.sendInput($0, to: surfaceID).isAccepted },
                sendKey: { adapter.sendKeyEvent($0, to: surfaceID).isAccepted }
            )
        case .herdr(let herdr):
            let paneID = try pane.map { try resolveHerdrPane($0, herdr) } ?? focusedHerdrPane(herdr)
            guard paneID == herdr.inputPaneID else {
                throw AgentControlError.failed("Herdr runs shortcuts only in the focused pane. Call focus_pane first.")
            }
            executor = ShortcutExecutor(
                sendText: { herdr.sendText($0).isAccepted },
                sendKey: { herdr.sendKey($0, toPane: paneID).isAccepted }
            )
        }
        guard await executor.execute(shortcut) else {
            throw AgentControlError.failed("Couldn't run the shortcut \(shortcut.title).")
        }
    }

    // MARK: Settings

    func settings() -> TerminalSettings {
        model?.terminalSettings ?? .default
    }

    func updateSettings(theme: TerminalTheme?, fontSize: Float32?) async {
        await model?.updateTerminalSettings { settings in
            if let theme { settings.theme = theme }
            if let fontSize { settings.fontSize = fontSize }
        }
    }

    // MARK: Sessions

    func killSession(_ session: String) async throws {
        let model = try requireModel()
        let shown = try requireTerminal()
        guard case .tmux(let tmux) = shown.backend else { throw AgentControlError.tmuxOnly }
        let isShown = session == tmux.topology.sessionName
        do {
            try await tmux.session.killSession(named: session)
        } catch TmuxCommandError.sessionUnavailable where isShown {
            // tmux ends this client's attachment before it answers a kill of its own session.
        } catch TmuxCommandError.commandFailed(let message) {
            throw AgentControlError.failed(message.isEmpty ? "tmux couldn't kill \(session)." : message)
        } catch let error as TmuxCommandError {
            throw AgentControlError.failed(error.errorDescription ?? "tmux couldn't kill \(session).")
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
        guard case .tmux(let tmux) = try requireTerminal().backend else { throw AgentControlError.tmuxOnly }
        do {
            return try await tmux.session.runTmuxCommand(args)
        } catch let error as TmuxCommandError {
            throw AgentControlError.failed(error.errorDescription ?? "tmux refused the command.")
        }
    }

    func agents() -> [AgentHerdrAgentSummary] {
        guard let model else { return [] }
        return model.activeSessions.flatMap { session -> [AgentHerdrAgentSummary] in
            guard model.hasTerminalRuntime(for: session),
                  case .herdr(let herdr) = model.terminalRuntime(for: session)
            else { return [] }
            return herdr.agents.agents.map { agent in
                let program: String? = switch agent.program {
                case .agent(let name): name
                case .terminal: nil
                }
                return AgentHerdrAgentSummary(
                    name: agent.givenName ?? agent.name, program: program,
                    workspace: agent.workspaceName, pane: agent.paneID, state: agent.state.word
                )
            }
        }
    }

    // MARK: The terminal on screen

    private struct TmuxTerminal {
        let model: TmuxScreenModel
        let session: TmuxTerminalSession
        let topology: TmuxSessionController.TopologySnapshot
        var adapter: TmuxTerminalScreenAdapter { model.terminalScreenAdapter }

        var focusedPane: TmuxPaneID? {
            topology.windows.first { $0.id == topology.activeWindowID }?.activePaneID
        }

        func isInActiveWindow(_ paneID: TmuxPaneID) -> Bool {
            topology.panes.contains { $0.id == paneID && $0.windowID == topology.activeWindowID }
        }
    }

    private enum Backend {
        case tmux(TmuxTerminal)
        case herdr(HerdrScreenModel)
    }

    private struct ShownTerminal {
        let session: ActiveTerminalSession
        let backend: Backend
    }

    private func requireModel() throws -> RemuxRootModel {
        guard let model else { throw AgentControlError.failed("Remux isn't ready.") }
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
            return ShownTerminal(session: shown.session, backend: .tmux(TmuxTerminal(model: tmuxModel, session: session, topology: topology)))
        case .herdr(let herdr)?:
            return ShownTerminal(session: shown.session, backend: .herdr(herdr))
        case nil:
            throw AgentControlError.failed("The session is still connecting. Try again in a moment.")
        }
    }

    // MARK: tmux windows and panes

    /// The windows' real indexes as last read for `topology`'s windows; a read is started when they changed.
    private func cachedWindowIndexes(
        for session: TmuxTerminalSession,
        topology: TmuxSessionController.TopologySnapshot
    ) -> [TmuxWindowID: Int]? {
        let key = topology.windows.map(\.id)
        if let cached = windowIndexes, cached.session == ObjectIdentifier(session) {
            if cached.windowIDs != key, windowIndexRefresh?.key != key {
                startWindowIndexRefresh(for: session, key: key)
            }
            return cached.indexes
        }
        if windowIndexRefresh?.key != key { startWindowIndexRefresh(for: session, key: key) }
        return nil
    }

    private func startWindowIndexRefresh(for session: TmuxTerminalSession, key: [TmuxWindowID]) {
        let task = Task { @MainActor [weak self, weak session] in
            guard let session else { return }
            let indexes = try? await session.windowIndexes()
            guard let self else { return }
            self.windowIndexes = WindowIndexes(session: ObjectIdentifier(session), windowIDs: key, indexes: indexes)
            if self.windowIndexRefresh?.key == key { self.windowIndexRefresh = nil }
        }
        windowIndexRefresh = (key, task)
    }

    private func refreshWindowIndexes(for session: TmuxTerminalSession, topology: TmuxSessionController.TopologySnapshot) async {
        let key = topology.windows.map(\.id)
        if let cached = windowIndexes, cached.session == ObjectIdentifier(session), cached.windowIDs == key { return }
        if windowIndexRefresh?.key != key { startWindowIndexRefresh(for: session, key: key) }
        await windowIndexRefresh?.task.value
    }

    private func tmuxWindows(_ tmux: TmuxTerminal) -> [AgentWindowSummary] {
        let indexes = cachedWindowIndexes(for: tmux.session, topology: tmux.topology)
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
        guard let surfaceID = tmux.adapter.inputSurfaceID(forPane: paneID) else {
            throw AgentControlError.failed("Pane \(Self.paneID(paneID)) isn't ready for input yet. Try again in a moment.")
        }
        return surfaceID
    }

    /// The surface of `paneID`, focusing its window first when it is in another one and waiting for the
    /// surface to come up.
    private func tmuxSurfaceShowing(_ paneID: TmuxPaneID, _ tmux: TmuxTerminal) async throws -> UUID {
        if !tmux.isInActiveWindow(paneID), let pane = tmux.topology.panes.first(where: { $0.id == paneID }) {
            try check(tmux.adapter.topLevelID(forWindow: pane.windowID).map(tmux.adapter.focusTopLevel), "focus the pane's window")
        }
        let deadline = ContinuousClock.now + settling.surfaceWait
        while true {
            if let surfaceID = tmux.adapter.inputSurfaceID(forPane: paneID) { return surfaceID }
            guard ContinuousClock.now < deadline else {
                throw AgentControlError.failed("Pane \(Self.paneID(paneID)) isn't ready for input yet. Try again in a moment.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Herdr windows and panes

    private func herdrWindows(_ herdr: HerdrScreenModel) -> [AgentWindowSummary] {
        Self.herdrTabs(herdr).map { AgentWindowSummary(id: $0.tab.id, index: nil, name: $0.name, active: $0.tab.id == herdr.layout?.tab?.tabID) }
    }

    private func resolveHerdrPane(_ argument: String, _ herdr: HerdrScreenModel) throws -> String {
        let panes = Self.herdrTabs(herdr).flatMap(\.tab.paneIDs)
        guard panes.contains(argument) else {
            throw AgentControlError.notFound(kind: "pane", name: argument, hint: "Panes: \(panes.joined(separator: ", ")).")
        }
        return argument
    }

    private func focusedHerdrPane(_ herdr: HerdrScreenModel) throws -> String {
        guard let pane = herdr.focusedPaneID else { throw AgentControlError.failed("No pane is focused. Call focus_pane first.") }
        return pane
    }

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

    private static func describe(_ window: AgentWindowSummary) -> String {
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

    /// The element named exactly `name`, else the one named so ignoring case.
    private static func match<Element>(_ name: String, in elements: [Element], name key: KeyPath<Element, String>) -> Element? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let exact = elements.first(where: { $0[keyPath: key] == trimmed }) { return exact }
        let folded = elements.filter { $0[keyPath: key].caseInsensitiveCompare(trimmed) == .orderedSame }
        return folded.count == 1 ? folded[0] : nil
    }

    static func windowID(_ id: TmuxWindowID) -> String { "@\(id.rawValue)" }
    static func paneID(_ id: TmuxPaneID) -> String { "%\(id.rawValue)" }

    // MARK: Outcomes

    private func check(_ outcome: GhosttyTerminalActionOutcome?, _ action: String) throws {
        guard outcome?.isHandled == true else { throw AgentControlError.failed("Couldn't \(action).") }
    }

    private func check(_ handled: Bool, _ action: String) throws {
        guard handled else { throw AgentControlError.failed("Couldn't \(action).") }
    }

    private func check(_ result: FocusedTerminalInputSubmissionResult, _ action: String) throws {
        guard result.isAccepted else { throw AgentControlError.failed("Couldn't \(action): \(result).") }
    }

    // MARK: Keys

    /// Ctrl+U, which clears the line a shell prompt holds.
    static let clearLine = "\u{15}"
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
