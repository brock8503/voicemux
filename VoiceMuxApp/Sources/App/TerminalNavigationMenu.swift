import SwiftUI

// MARK: - What the menu lists

struct TerminalNavigationServer: Identifiable, Equatable {
    let id: SavedServer.ID
    let name: String
    let isCurrent: Bool
}

struct TerminalNavigationSession: Identifiable, Equatable {
    /// How the session opens: one already open, one opened before, or one the server's list found.
    enum Route: Hashable {
        case active(SavedWorkspace.ID)
        case recent(SavedWorkspace.ID)
        case available(RemoteSessionIdentity)
    }

    let id: Route
    let name: String
    /// Open on this phone, so its windows are live.
    let isConnected: Bool
    /// The session on screen.
    let isCurrent: Bool
    /// How many windows it has, as its server's newest list says; nil when the list doesn't say.
    var windowCount: Int? = nil
}

struct TerminalNavigationWindow: Identifiable, Equatable {
    let id: UUID
    let name: String
    let paneCount: Int
    let isCurrent: Bool
    var renameField: TerminalRenameField?
    var closeConfirmation: GhosttyCloseConfirmation?
    /// The window's number in tmux, when known.
    var index: Int? = nil
}

struct TerminalNavigationPane: Identifiable, Equatable {
    let id: UUID
    let title: String
    let detail: String
    let isCurrent: Bool
    var renameField: TerminalRenameField?
    var closeConfirmation: GhosttyCloseConfirmation?
    /// Whether `title` is the pane's own (its title, name or command) rather than "Pane N", which stands in
    /// until the server has said what the pane is.
    var isNamed = true
    var agentState: TerminalPaneAgentState? = nil
    /// The pane's number in its tmux window, when known.
    var index: Int? = nil
}

/// The column of tmux numbers before each title: right-aligned on the colon so titles never move.
enum TerminalNavigationIndexColumn {
    /// The column's digits: at least two, so a list crossing from 9 to 10 doesn't move its titles, and more only
    /// when a number needs them. 0 when no number is known, and no column is drawn.
    static func digits(_ indexes: [Int?]) -> Int {
        guard let widest = indexes.compactMap({ $0 }).map({ String($0).count }).max() else { return 0 }
        return max(2, widest)
    }

    /// A row's label in the column: its number, or for a row with none an invisible one as wide, so every title in
    /// the list starts at the same x. Nil when the list draws no column.
    static func cell(_ index: Int?, digits: Int) -> (text: String, isBlank: Bool)? {
        guard digits > 0 else { return nil }
        return index.map { (label($0, digits: digits), false) } ?? (label(0, digits: digits), true)
    }

    /// "9:" padded with figure spaces to `digits`, which a monospaced-digit font sets as wide as a digit.
    static func label(_ index: Int, digits: Int) -> String {
        let number = String(index)
        return String(repeating: "\u{2007}", count: max(0, digits - number.count)) + number + ":"
    }
}

/// A coding agent's state in a pane, as `tmux-agent-status` records it in `@agent_active`.
enum TerminalPaneAgentState: Equatable, Sendable {
    case idle, working, needsAttention

    /// "0", "1" or "2"; anything else is no agent.
    init?(tmuxValue: some StringProtocol) {
        switch tmuxValue {
        case "0": self = .idle
        case "1": self = .working
        case "2": self = .needsAttention
        default: return nil
        }
    }

    /// Lower is more urgent: an agent that needs the user, then one at work, then one waiting.
    var urgency: Int {
        switch self {
        case .needsAttention: 0
        case .working: 1
        case .idle: 2
        }
    }
}

/// A window's agents, as its row in the navigation menu shows them after its pane count: a dot for each pane
/// running an agent, most urgent first, at most `cap`, and how many more past those.
struct TerminalNavigationAgentDots: Equatable {
    static let cap = 4

    let shown: [TerminalPaneAgentState]
    let more: Int
    private let ordered: [TerminalPaneAgentState]

    /// Nil when no pane runs an agent: such a window has no dots.
    init?(_ states: [TerminalPaneAgentState]) {
        guard !states.isEmpty else { return nil }
        ordered = states.sorted { $0.urgency < $1.urgency }
        shown = Array(ordered.prefix(Self.cap))
        more = ordered.count - shown.count
    }

    /// How VoiceOver reads the dots: "1 agent needs attention, 2 working, 1 idle".
    var accessibilityText: String {
        let states: [TerminalPaneAgentState] = [.needsAttention, .working, .idle]
        let groups: [(TerminalPaneAgentState, Int)] = states.compactMap { state in
            let count = ordered.filter { $0 == state }.count
            return count > 0 ? (state, count) : nil
        }
        return groups.enumerated().map { index, group in
            let (state, count) = group
            let noun = index == 0 ? (count == 1 ? " agent" : " agents") : ""
            let words = switch state {
            case .needsAttention: count == 1 ? "needs attention" : "need attention"
            case .working: "working"
            case .idle: "idle"
            }
            return "\(count)\(noun) \(words)"
        }.joined(separator: ", ")
    }
}

/// "session › window › pane": where the user is, as the terminal's top row names it.
struct TerminalLocationTitle: Equatable {
    let session: String
    let window: String?
    /// The current pane's title; nil when the backend has no pane segment.
    let pane: String?

    static func make(
        sessionName: String,
        window: TerminalNavigationWindow?,
        panes: [TerminalNavigationPane],
        showsPane: Bool
    ) -> TerminalLocationTitle {
        let pane = showsPane
            // Left out until the pane's name is known, so the title doesn't show "Pane N" and then rename it.
            ? panes.first(where: \.isCurrent).flatMap { $0.isNamed ? $0.title : nil }
            : nil
        return TerminalLocationTitle(session: sessionName, window: window?.name, pane: pane)
    }

    /// How the title fits its row: on one line with names shortened as needed, or on two lines (the pane
    /// over "session › window") once one line would cut the names past their shortest.
    enum Fit: Equatable {
        case oneLine(session: String, window: String?, pane: String?)
        case twoLines
    }

    /// Fits "session › window › pane" into `width`. The session gives way first, then the window, each down
    /// to three letters around a "…"; then the pane, down to six. Past that, two lines.
    func fit(in width: CGFloat, separator: String, measure: (String) -> CGFloat) -> Fit {
        var names: [(name: String, keep: Int)] = [(session, 3)]
        if let window { names.append((window, 3)) }
        if let pane { names.append((pane, 6)) }
        var lengths = names.map(\.name.count)
        let separators = measure(separator) * CGFloat(names.count - 1)
        func shown(_ i: Int) -> String { Self.shortened(names[i].name, to: lengths[i]) }
        func total() -> CGFloat { separators + names.indices.reduce(0) { $0 + measure(shown($1)) } }

        for i in names.indices {
            let floor = Self.shortest(names[i].name, keeping: names[i].keep)
            while total() > width, lengths[i] > floor { lengths[i] -= 1 }
        }
        guard total() <= width else { return .twoLines }
        var shownNames = names.indices.map(shown)
        let session = shownNames.removeFirst()
        let shownWindow = window == nil ? nil : shownNames.removeFirst()
        return .oneLine(session: session, window: shownWindow, pane: pane == nil ? nil : shownNames.first)
    }

    /// `name` in `length` characters: whole, or cut in the middle, keeping its first letter and its end:
    /// "voiceterm", "v…ceterm", "v…eterm", down to "v…rm".
    static func shortened(_ name: String, to length: Int) -> String {
        guard length < name.count else { return name }
        return String(name.prefix(1)) + "…" + String(name.suffix(max(0, length - 2)))
    }

    /// `name` shortened just enough to fit `width`, but to no fewer than `keeping` letters.
    static func shortened(_ name: String, toFit width: CGFloat, keeping: Int, measure: (String) -> CGFloat) -> String {
        var length = name.count
        let floor = shortest(name, keeping: keeping)
        while length > floor, measure(shortened(name, to: length)) > width { length -= 1 }
        return shortened(name, to: length)
    }

    /// The fewest characters `name` may shrink to: `keeping` letters and the "…".
    static func shortest(_ name: String, keeping: Int) -> Int {
        min(name.count, keeping + 1)
    }
}

/// Where the menu is: each level lists the children of the one before it.
enum TerminalNavigationMenuLevel: Hashable {
    case servers
    case sessions(SavedServer.ID)
    /// A session's actions, which Edit on its row opens.
    case session(SavedServer.ID, TerminalNavigationSession.Route)
    case windows
    case panes(windowID: UUID)
    case pane(windowID: UUID, paneID: UUID)
    /// A window's actions, which Edit on its row opens.
    case window(windowID: UUID)
    /// The layouts a window's Layout offers.
    case layout(windowID: UUID)

    /// The level a back link goes to; nil at the top.
    var parent: TerminalNavigationMenuLevel? {
        switch self {
        case .servers: nil
        case .sessions: .servers
        case .session(let serverID, _): .sessions(serverID)
        case .windows: nil
        case .panes: .windows
        case .pane(let windowID, _): .panes(windowID: windowID)
        case .window: .windows
        case .layout(let windowID): .window(windowID: windowID)
        }
    }
}

/// What the app around the terminal offers the menu: its servers and their sessions.
struct TerminalNavigationContext {
    var servers: [TerminalNavigationServer] = []
    var currentServerID: SavedServer.ID?
    var sessions: (SavedServer.ID) -> [TerminalNavigationSession] = { _ in [] }
    var refreshSessions: (SavedServer.ID) -> Void = { _ in }
    var openSession: (TerminalNavigationSession.Route) -> Void = { _ in }
    /// tmux renamed the session to the name given: the app saves it, so the session reattaches by it.
    var sessionRenamed: (TerminalNavigationSession.Route, String) -> Void = { _, _ in }
    var connectServer: (SavedServer.ID) -> Void = { _ in }
    var newSession: (SavedServer.ID) -> Void = { _ in }
    var addServer: () -> Void = {}
    var openSettings: () -> Void = {}
    var goHome: () -> Void = {}

    static var empty: TerminalNavigationContext { TerminalNavigationContext() }

    var currentServer: TerminalNavigationServer? {
        servers.first { $0.id == currentServerID }
    }
}

/// What the terminal on screen offers the menu: its windows and panes, and what can be done to them.
struct TerminalNavigationTopology {
    var sessionName: String
    var windowNoun: GhosttyTopLevelNoun
    var windows: [TerminalNavigationWindow]
    var panes: (UUID) -> [TerminalNavigationPane]
    var isPaneZoomed: Bool
    var canCreateWindow: Bool
    var selectWindow: (UUID) -> Void
    var selectPane: (UUID) -> Void
    var createWindow: () -> Void
    /// Splits the window's active pane, whichever window is on screen.
    var splitPane: (_ windowID: UUID, _ downward: Bool) -> Void
    var zoomPane: (UUID, Bool) -> Void
    var renameWindow: (UUID, String) -> Void
    var renamePane: (UUID, String) -> Void
    var closeWindow: (UUID) -> Void
    var closePane: (UUID, _ windowID: UUID) -> Void
    /// Joins the pane beside the other; false, with nothing sent, when either is gone from the terminal.
    var movePane: (_ paneID: UUID, _ besidePaneID: UUID) -> Bool
    var selectLayout: (UUID, TmuxSessionController.LayoutPreset) -> Void
    var moveWindow: (UUID, TerminalNavigationWindowMove) -> Void
    /// Renames the session on screen and returns the name tmux gave it; nil if tmux refused.
    var renameSession: (String) async -> String? = { _ in nil }
    /// How many other clients are attached to the session on screen; nil when tmux didn't say.
    var otherClientCount: () async -> Int? = { nil }
    /// Detaches the session's other clients, one by one.
    var detachOtherClients: () async -> Void = {}
    /// Kills the session on screen and, once it is gone, closes its terminal.
    var closeSession: () -> Void = {}
    /// How many pane moves tmux has refused this session; a rise while a Move is pending is that Move's.
    var paneMoveFailures = 0
}

// MARK: - Projection

enum TerminalNavigationProjection {
    /// The servers, the current one first, as the switcher orders them.
    static func servers(_ servers: [SavedServer], currentServerID: SavedServer.ID?) -> [TerminalNavigationServer] {
        SessionSwitcherProjection.orderedServers(servers, currentServerID: currentServerID).map {
            TerminalNavigationServer(id: $0.id, name: $0.displayName, isCurrent: $0.id == currentServerID)
        }
    }

    /// One server's sessions: the open ones, then the recent ones, then the rest its list found.
    static func sessions(
        on serverID: SavedServer.ID,
        snapshot: ConnectionLibrarySnapshot,
        activeSessions: [ActiveTerminalSession],
        discoveries: [SavedServer.ID: ServerSessionDiscovery],
        selectedSessionID: SavedWorkspace.ID?
    ) -> [TerminalNavigationSession] {
        let projection = SessionSwitcherProjection(
            snapshot: snapshot,
            activeSessions: activeSessions,
            discoveries: discoveries,
            selectedSessionID: selectedSessionID
        )
        let activeServerIDs = Dictionary(activeSessions.map { ($0.id, $0.target.server.id) }, uniquingKeysWith: { a, _ in a })
        let discovery = discoveries[serverID]
        func windowCount(_ backend: SessionBackend, _ name: String) -> Int? {
            discovery?[backend].sessions.first { $0.name == name }?.windowCount
        }
        func windowCount(ofWorkspace id: SavedWorkspace.ID) -> Int? {
            snapshot.workspace(id: id).flatMap { windowCount($0.backend, $0.sessionName) }
        }
        let active = projection.activeSessions
            .filter { activeServerIDs[$0.id] == serverID }
            .map {
                TerminalNavigationSession(
                    id: .active($0.id), name: $0.sessionName, isConnected: true, isCurrent: $0.isSelected,
                    windowCount: windowCount(ofWorkspace: $0.id)
                )
            }
        let recent = projection.recentSessions
            .filter { snapshot.workspace(id: $0.id)?.serverID == serverID }
            .map {
                TerminalNavigationSession(
                    id: .recent($0.id), name: $0.sessionName, isConnected: false, isCurrent: false,
                    windowCount: windowCount(ofWorkspace: $0.id)
                )
            }
        let available = projection.availableSessions(on: serverID).map {
            TerminalNavigationSession(
                id: .available($0.id), name: $0.id.locator.name, isConnected: false, isCurrent: false,
                windowCount: windowCount($0.id.locator.backend, $0.id.locator.name)
            )
        }
        return active + recent + available
    }

    static func windows(_ projection: GhosttyWindowSelectionSheetRenderProjection) -> [TerminalNavigationWindow] {
        let windows = projection.windows.map {
            TerminalNavigationWindow(
                id: $0.id,
                name: $0.displayName,
                paneCount: $0.paneCount,
                isCurrent: $0.isSelected,
                renameField: $0.renameField,
                closeConfirmation: $0.closeConfirmation,
                index: $0.tmuxIndex
            )
        }
        // tmux numbers its windows in order, once it has said every window's number.
        guard windows.allSatisfy({ $0.index != nil }) else { return windows }
        return windows.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    /// A pane's directory as a path the user recognizes: a home directory (`/Users/<name>`, `/home/<name>`,
    /// `/root`) shortened to "~", the rest kept, so it reads as a path and not a name.
    static func displayPath(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        let homeDepth: Int
        if parts.first == "root" { homeDepth = 1 }
        else if parts.count >= 2, parts[0] == "Users" || parts[0] == "home" { homeDepth = 2 }
        else { return path }
        let rest = parts.dropFirst(homeDepth)
        return rest.isEmpty ? "~" : "~/" + rest.joined(separator: "/")
    }

    /// The window's panes, each named by its title, name or command. Panes that share a name (two shells, both
    /// "zsh") take their place in the window after it, "zsh (2)", so the list, its labels and the terminal's title
    /// tell them apart.
    static func panes(_ projection: GhosttyPaneSelectionSheetRenderProjection) -> [TerminalNavigationPane] {
        let names = projection.panes.map { pane in
            pane.title?.nonEmpty ?? pane.renameField?.name.nonEmpty
                ?? pane.currentCommand.trimmingCharacters(in: .whitespaces).nonEmpty
        }
        let shared = Set(Dictionary(grouping: names.compactMap { $0 }, by: { $0 }).filter { $0.value.count > 1 }.keys)
        return projection.panes.enumerated().map { index, pane in
            let folder = displayPath(pane.currentPath)
            let name = names[index]
            return TerminalNavigationPane(
                id: pane.id,
                title: name.map { shared.contains($0) ? "\($0) (\(index + 1))" : $0 } ?? "Pane \(index + 1)",
                detail: folder,
                isCurrent: pane.id == projection.selectedPaneID,
                renameField: pane.renameField,
                closeConfirmation: pane.closeConfirmation,
                isNamed: name != nil,
                agentState: pane.agentState,
                index: pane.tmuxIndex
            )
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - The menu

/// One floating glass menu for servers, sessions, windows and panes. Each row's leading icon goes there now;
/// its title opens the level under it.
struct TerminalNavigationMenu: View {
    let context: TerminalNavigationContext
    let topology: TerminalNavigationTopology
    @Binding var level: TerminalNavigationMenuLevel
    let onClose: () -> Void
    /// The most height the menu may take, so it never reaches the toolbar, which the keyboard pushes up.
    var maxHeight: CGFloat = .infinity
    /// The width the menu is shown in: it takes that less 16 points a side, between 280 and 340 points.
    var availableWidth: CGFloat
    /// Whether the level it opens on starts at its top rather than at the current row: as the navigation
    /// button opens it. Every level the user moves to after starts at the current row.
    var opensAtTop = false
    /// Whether one of the menu's alerts is asking for text, with its field taking the keyboard: the screen under it
    /// keeps the terminal from claiming the keyboard meanwhile, and gives it back once the alert goes.
    var onTextInputChange: (Bool) -> Void = { _ in }

    @State private var hasMovedLevel = false

    @State private var rename: RenameRequest?
    @State private var renameText = ""
    @State private var close: CloseRequest?
    @State private var move: MoveRequest?
    @State private var windowMove: WindowMoveRequest?
    @State private var moveText = ""
    /// How many other clients the session grid's session has, as tmux last said; nil until it has.
    @State private var otherClients: Int?
    /// The row swiped open on its Edit button; one at a time.
    @State private var editingRowID: String?
    /// A moved pane on its way to its new window: the menu shows that window's panes until the pane is in it,
    /// then the pane's grid there; if tmux refuses it, its grid in its own window again.
    @State private var pendingMove: TerminalNavigationPendingPaneMove?
    /// The pending move has waited `moveGiveUpDelay` with neither an arrival nor a refusal.
    @State private var isPendingMoveExpired = false

    /// How long the menu waits on a move tmux neither makes nor refuses before it stops waiting.
    static let moveGiveUpDelay: Duration = .seconds(15)

    /// An alert with a text field is up.
    private var isPresentingTextInput: Bool { rename != nil || move != nil || windowMove != nil }

    private struct RenameRequest: Identifiable {
        enum Target { case window(UUID), pane(UUID), session(TerminalNavigationSession.Route) }
        let id = UUID()
        let target: Target
        let title: String
        let placeholder: String
    }

    private struct MoveRequest: Identifiable {
        let id = UUID()
        let paneID: UUID
        let windowID: UUID
        let index: Int?
        let title: String
    }

    private struct WindowMoveRequest: Identifiable {
        let id = UUID()
        let windowID: UUID
        let index: Int
        let name: String
    }

    private struct CloseRequest: Identifiable {
        enum Target { case window(UUID), pane(UUID, windowID: UUID), session }
        let id = UUID()
        let target: Target
        let confirmation: GhosttyCloseConfirmation
    }

    /// The menu's width in `available` points: 16 points clear of each side, at least 280 points (three tiles of a
    /// grid a row) and at most 340 (four), the share of a big phone's screen the menu took before it grew with the
    /// screen, which the user preferred.
    static func width(available: CGFloat) -> CGFloat {
        min(340, max(280, available - 32))
    }

    private var width: CGFloat { Self.width(available: availableWidth) }

    static let rowHeight: CGFloat = 58
    static let iconColumn: CGFloat = 48
    static let indicatorColumn: CGFloat = 16
    static let backingOpacity: CGFloat = 0.7

    /// The header's height, back link and title, which the rows' scroll height leaves room for.
    static let headerHeight: CGFloat = 52

    var body: some View {
        withWindowMove(withMove(menu))
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) { rows }
                }
                .scrollBounceBehavior(.basedOnSize)
                // A fresh scroll view per level, so each opens with the session, window or pane the user is on
                // in view once its rows are laid out, instead of keeping the last level's offset.
                .id(level)
                .onAppear { if !opensAtTop || hasMovedLevel { scrollToCurrent(proxy) } }
                .onChange(of: level) { _, _ in hasMovedLevel = true; editingRowID = nil; scrollToCurrent(proxy) }
                // A scroll closes a row swiped open on Edit.
                .onScrollPhaseChange { _, phase in if phase == .interacting { editingRowID = nil } }
                // A tap on the title while the button's menu is open: its part's level, at the current row.
                .onChange(of: opensAtTop) { _, atTop in if !atTop { scrollToCurrent(proxy) } }
            }
            // Its rows scroll in what's left below the header, at most 420.
            .frame(maxHeight: max(Self.rowHeight, min(420, maxHeight - Self.headerHeight)))
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        // A tap on the menu that misses its controls stays in the menu, instead of reaching the tap catcher behind
        // it, which closes the menu.
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.clear)
                .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .onTapGesture {}
                .accessibilityHidden(true)
        }
        // Its rows sit over the terminal's text, which read through the glass (and iOS 18's lighter fill) and
        // made them hard to read: a backing in the theme's own background keeps the glass but quiets what's behind.
        .background(
            VoiceMuxAppPalette.background.opacity(Self.backingOpacity),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .ghosttyChromeGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), isInteractive: false)
        // The menu's icons and actions are the theme's accent; the app's toolbars stay white.
        .tint(VoiceMuxAccent.fill)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.navigation.menu")
        .animation(.snappy(duration: 0.22), value: level)
        .onChange(of: isPresentingTextInput) { _, presenting in onTextInputChange(presenting) }
        .onDisappear { if isPresentingTextInput { onTextInputChange(false) } }
        .alert(rename?.title ?? "", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField(rename?.placeholder ?? "", text: $renameText)
                .accessibilityIdentifier("terminal.navigation.rename.field")
            Button("Cancel", role: .cancel) { rename = nil }
            Button("Rename") { commitRename() }
                .disabled(!TerminalRenameField.accepts(renameText))
                .accessibilityIdentifier("terminal.navigation.rename.save")
        }
        .alert(
            close?.confirmation.title ?? "",
            isPresented: Binding(get: { close != nil }, set: { if !$0 { close = nil } }),
            presenting: close
        ) { request in
            Button("Cancel", role: .cancel) {}
            Button(request.confirmation.action, role: .destructive) { performClose(request.target) }
        } message: { request in
            Text(request.confirmation.message)
        }
    }

    /// The Move alert, and the moved pane's grid once the pane is in its new window.
    private func withMove(_ content: some View) -> some View {
        content
            .alert(
                move.map(moveTitle) ?? "",
                isPresented: Binding(get: { move != nil }, set: { if !$0 { move = nil } }),
                presenting: move
            ) { request in
                TextField("W:P", text: $moveText)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("terminal.navigation.move.field")
                Button("Cancel", role: .cancel) {}
                Button("Move") { commitMove(request) }
                    .disabled(moveTarget(request) == nil)
                    .accessibilityIdentifier("terminal.navigation.move.confirm")
            } message: { request in
                Text("Enter the window and pane, as W:P. \(request.title) joins that window beside that pane.")
            }
            .onChange(of: pendingMoveStep) { _, step in applyPendingMoveStep(step) }
            // Never a pane's grid in a window it isn't in: the pane's grid where it is now, or the window's panes.
            .onChange(of: correctedLevel) { _, corrected in if let corrected { level = corrected } }
            .task(id: pendingMove) {
                guard pendingMove != nil else { return }
                try? await Task.sleep(for: Self.moveGiveUpDelay)
                if !Task.isCancelled { isPendingMoveExpired = true }
            }
            // A server's sessions are listed afresh whenever they're shown, from its row or back from its windows.
            .task(id: level) {
                if case .sessions(let serverID) = level { context.refreshSessions(serverID) }
            }
            // Leaving the target window's panes first gives up on showing the moved pane.
            .onChange(of: level) { _, newLevel in
                if let pending = pendingMove, newLevel != .panes(windowID: pending.targetWindowID) { pendingMove = nil }
            }
    }

    /// A window's Move alert: its new number, which another window having swaps the two.
    private func withWindowMove(_ content: some View) -> some View {
        content
            .alert(
                windowMove.map { "Move \($0.index): \($0.name)" } ?? "",
                isPresented: Binding(get: { windowMove != nil }, set: { if !$0 { windowMove = nil } }),
                presenting: windowMove
            ) { request in
                TextField("N", text: $moveText)
                    .keyboardType(.numberPad)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("terminal.navigation.move.field")
                Button("Cancel", role: .cancel) {}
                Button("Move") { commitWindowMove(request) }
                    .disabled(windowMoveTarget(request) == nil)
                    .accessibilityIdentifier("terminal.navigation.move.confirm")
            } message: { _ in
                Text("Enter the window's new number. If another window has it, the two swap.")
            }
    }

    /// "Move 1: vim", or "Move vim" while the pane's number isn't known.
    private func moveTitle(_ request: MoveRequest) -> String {
        request.index.map { "Move \($0): \(request.title)" } ?? "Move \(request.title)"
    }

    /// What to do about the moved pane in the topology now; nil with no move pending.
    private var pendingMoveStep: TerminalNavigationMove.PendingStep? {
        pendingMove.map {
            TerminalNavigationMove.pendingStep(
                $0, failures: topology.paneMoveFailures, isExpired: isPendingMoveExpired, panes: topology.panes
            )
        }
    }

    /// The level to go to when the menu shows a pane's grid in a window the pane has left, or a session's grid for a
    /// session gone from its server's list; nil while it's where it was.
    private var correctedLevel: TerminalNavigationMenuLevel? {
        // A session's grid whose session is gone: its server's sessions.
        if case .session(let serverID, let route) = level {
            return context.sessions(serverID).contains { $0.id == route } ? nil : .sessions(serverID)
        }
        return TerminalNavigationMove.correctedLevel(level, windows: topology.windows, panes: topology.panes)
    }

    private func applyPendingMoveStep(_ step: TerminalNavigationMove.PendingStep?) {
        guard let pending = pendingMove, let step else { return }
        switch step {
        case .wait:
            return
        case .openGrid:
            pendingMove = nil
            level = .pane(windowID: pending.targetWindowID, paneID: pending.paneID)
        case .returnToSource:
            pendingMove = nil
            level = .pane(windowID: pending.sourceWindowID, paneID: pending.paneID)
        case .giveUp:
            pendingMove = nil
        }
    }

    /// After the level's rows have laid out: scrolling at once lands on the old rows, or on none.
    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(TerminalNavigationRow.currentAnchor, anchor: .center) }
    }

    // MARK: Header

    private var header: some View {
        // The level's name centered over the rows; the back chevron alone on the leading side, since the
        // terminal's title already says where the user is, and Home on the trailing side on every level. The servers,
        // the top level, have Settings where back would be.
        headerTitle
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.headerButtonWidth)
            .padding(.top, 6)
            .frame(height: Self.headerHeight)
            .overlay(alignment: .leading) {
                if level == .servers {
                    headerButton("gearshape", edge: .leading, label: "Settings", identifier: "terminal.navigation.settings") {
                        onClose(); context.openSettings()
                    }
                } else if let back = backLink {
                    headerButton("chevron.left", edge: .leading, label: "Back to \(back.title)",
                                 identifier: "terminal.navigation.back", action: back.action)
                }
            }
            .overlay(alignment: .trailing) {
                headerButton("house", edge: .trailing, label: "Home", identifier: "terminal.navigation.home", action: goHome)
            }
    }

    /// A list's name in small capitals; a grid's "N: title", the number in the index column's ink.
    @ViewBuilder
    private var headerTitle: some View {
        if let grid = gridHeader {
            // The list's title style: its caption, in capitals, in the secondary ink.
            Text(grid.index.map { "\($0): \(grid.title)" } ?? grid.title)
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(grid.index.map { "\($0): \(grid.title)" } ?? grid.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("terminal.navigation.menu.header")
        } else {
            Text(levelTitle)
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
        }
    }

    /// A grid level's header: the item's tmux number, when known, and its title.
    private var gridHeader: (index: Int?, title: String)? {
        switch level {
        case .pane(let windowID, let paneID):
            let pane = topology.panes(windowID).first { $0.id == paneID }
            return (pane?.index, pane?.title ?? "Pane")
        case .window(let windowID):
            return (topology.windows.first { $0.id == windowID }?.index, windowName(windowID))
        case .layout(let windowID):
            return (topology.windows.first { $0.id == windowID }?.index, "Layout")
        case .session(let serverID, let route):
            // Sessions have no number: the header is the name alone.
            return (nil, session(route, on: serverID)?.name ?? "Session")
        default:
            return nil
        }
    }

    /// How far in from the menu's edge a header button takes taps: well past its glyph, so a thumb that lands
    /// beside or below the glyph still hits it.
    static let headerButtonWidth: CGFloat = 64

    /// A glyph 18 points in from the menu's edge whose button fills the header's height and `headerButtonWidth`.
    private func headerButton(
        _ systemImage: String,
        edge: HorizontalEdge,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.tint)
                .padding(edge == .leading ? .leading : .trailing, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .leading : .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: Self.headerButtonWidth)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    /// Disconnects and returns to Home.
    private func goHome() {
        onClose(); context.goHome()
    }

    private var backLink: (title: String, action: () -> Void)? {
        switch level {
        case .servers:
            return nil
        case .sessions:
            return ("Servers", { level = .servers })
        case .session(let serverID, _):
            return ("Sessions", { level = .sessions(serverID) })
        case .windows:
            return (context.currentServer?.name ?? "Sessions", {
                if let id = context.currentServerID { level = .sessions(id) } else { level = .servers }
            })
        case .panes:
            return (topology.sessionName, { level = .windows })
        case .pane(let windowID, _):
            return (windowName(windowID), { level = .panes(windowID: windowID) })
        case .window:
            return (topology.windowNoun.plural, { level = .windows })
        case .layout(let windowID):
            return (windowName(windowID), { level = .window(windowID: windowID) })
        }
    }

    private var levelTitle: String {
        switch level {
        case .servers: "Servers"
        case .sessions: "Sessions"
        case .session: "Session"
        case .windows: topology.windowNoun.plural
        case .panes: "Panes"
        case .pane: "Pane"
        case .window: topology.windowNoun.singular
        case .layout: "Layout"
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var rows: some View {
        switch level {
        case .servers:
            serverRows
        case .sessions(let serverID):
            sessionRows(serverID)
        case .session(let serverID, let route):
            sessionGrid(serverID, route)
        case .windows:
            windowRows
        case .panes(let windowID):
            paneRows(windowID)
        case .pane(let windowID, let paneID):
            paneGrid(windowID: windowID, paneID: paneID)
        case .window(let windowID):
            windowGrid(windowID)
        case .layout(let windowID):
            layoutGrid(windowID)
        }
    }

    @ViewBuilder
    private var serverRows: some View {
        ForEach(context.servers) { server in
            TerminalNavigationRow(
                identifier: "terminal.navigation.server.\(server.name)",
                title: server.name,
                detail: server.isCurrent ? "Connected" : nil,
                isCurrent: server.isCurrent,
                indicator: server.isCurrent ? .connected : nil,
                hasChildren: true,
                highlightsCurrent: false,
                onConnect: { onClose(); context.connectServer(server.id) },
                onOpen: { level = .sessions(server.id) }
            )
        }
        TerminalNavigationCenteredRow(identifier: "terminal.navigation.add-server", label: "Add Server") {
            Image(systemName: "plus")
        } action: {
            onClose(); context.addServer()
        }
    }

    @ViewBuilder
    private func sessionRows(_ serverID: SavedServer.ID) -> some View {
        let sessions = context.sessions(serverID)
        ForEach(sessions) { session in
            let identifier = "terminal.navigation.session.\(session.name)"
            TerminalNavigationRow(
                identifier: identifier,
                title: session.name,
                detail: sessionWindowCount(session).map { "\($0) \(windowNounWord($0))" },
                isCurrent: session.isCurrent,
                indicator: nil,
                // Only the session on screen has live windows to list.
                hasChildren: session.isCurrent,
                onConnect: { onClose(); if !session.isCurrent { context.openSession(session.id) } },
                onOpen: {
                    if session.isCurrent { level = .windows } else { onClose(); context.openSession(session.id) }
                },
                onEdit: { level = .session(serverID, session.id) }
            )
            .terminalNavigationSwipe(
                rowID: "session.\(session.id)", identifier: identifier, editingRowID: $editingRowID
            ) {
                level = .session(serverID, session.id)
            }
        }
        if sessions.isEmpty {
            Text("No sessions found")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
        }
        TerminalNavigationCenteredRow(identifier: "terminal.navigation.new-session", label: "New Session") {
            Image(systemName: "plus")
        } action: {
            onClose(); context.newSession(serverID)
        }
    }

    @ViewBuilder
    private var windowRows: some View {
        let windowDigits = TerminalNavigationIndexColumn.digits(topology.windows.map(\.index))
        ForEach(topology.windows) { window in
            let identifier = "terminal.navigation.window.\(window.name)"
            TerminalNavigationRow(
                identifier: identifier,
                title: window.name,
                index: TerminalNavigationIndexColumn.cell(window.index, digits: windowDigits)?.text,
                indexIsBlank: window.index == nil,
                number: window.index,
                detail: "\(window.paneCount) \(window.paneCount == 1 ? "pane" : "panes")",
                isCurrent: window.isCurrent,
                indicator: nil,
                hasChildren: true,
                agentDots: TerminalNavigationAgentDots(topology.panes(window.id).compactMap(\.agentState)),
                onConnect: { onClose(); topology.selectWindow(window.id) },
                onOpen: { level = .panes(windowID: window.id) },
                onEdit: { level = .window(windowID: window.id) }
            )
            .terminalNavigationSwipe(
                rowID: "window.\(window.id.uuidString)", identifier: identifier, editingRowID: $editingRowID
            ) {
                level = .window(windowID: window.id)
            }
        }
        if topology.canCreateWindow {
            TerminalNavigationCenteredRow(identifier: "terminal.navigation.new-window", label: "New \(topology.windowNoun.singular)") {
                Image(systemName: "plus")
            } action: {
                onClose(); topology.createWindow()
            }
        }
    }

    @ViewBuilder
    private func paneRows(_ windowID: UUID) -> some View {
        // Another window's active pane isn't where the user is, so only the current window's is marked.
        let isCurrentWindow = topology.windows.first(where: \.isCurrent)?.id == windowID
        let panes = topology.panes(windowID)
        let paneDigits = TerminalNavigationIndexColumn.digits(panes.map(\.index))
        ForEach(panes) { pane in
            // Another window's active pane is where its window opens, so its detail says so.
            let detail = [pane.detail.isEmpty ? nil : pane.detail, !isCurrentWindow && pane.isCurrent ? "active" : nil]
                .compactMap { $0 }.joined(separator: " \u{00B7} ")
            TerminalNavigationRow(
                identifier: "terminal.navigation.pane.\(pane.title)",
                title: pane.title,
                index: TerminalNavigationIndexColumn.cell(pane.index, digits: paneDigits)?.text,
                indexIsBlank: pane.index == nil,
                number: pane.index,
                detail: detail.isEmpty ? nil : detail,
                isCurrent: isCurrentWindow && pane.isCurrent,
                indicator: pane.agentState.map { .agent($0) },
                hasChildren: true,
                clampsText: true,
                // The pane's selection selects its window too, with the pane already active: the window never shows first.
                onConnect: { onClose(); topology.selectPane(pane.id) },
                onOpen: { level = .pane(windowID: windowID, paneID: pane.id) }
            )
        }
        TerminalNavigationSplitRow(
            // On the window being browsed, which may not be the one on screen: it is shown first, so the split is seen.
            onSplitRight: { onClose(); topology.selectWindow(windowID); topology.splitPane(windowID, false) },
            onSplitDown: { onClose(); topology.selectWindow(windowID); topology.splitPane(windowID, true) }
        )
    }

    private func paneGrid(windowID: UUID, paneID: UUID) -> some View {
        let pane = topology.panes(windowID).first { $0.id == paneID }
        let zoomed = pane?.isCurrent == true && topology.isPaneZoomed
        let canMove = TerminalNavigationMove.canMove(paneID, windows: topology.windows, panes: topology.panes)
        let tiles = pane.map { TerminalNavigationGrids.paneTiles($0, isZoomed: zoomed, canMove: canMove) } ?? []
        return TerminalNavigationTileGrid(tiles: tiles, menuWidth: width) { action in
            switch action {
            case .goTo:
                onClose(); topology.selectPane(paneID)
            case .zoom, .unzoom:
                onClose(); topology.selectPane(paneID); topology.zoomPane(paneID, action == .zoom)
            case .rename:
                guard let field = pane?.renameField else { return }
                renameText = field.name
                rename = RenameRequest(target: .pane(paneID), title: "Rename Pane", placeholder: field.placeholder)
            case .move:
                guard let pane else { return }
                moveText = ""
                move = MoveRequest(paneID: paneID, windowID: windowID, index: pane.index, title: pane.title)
            case .close:
                askClose(.pane(paneID, windowID: windowID), pane?.closeConfirmation)
            default:
                break
            }
        }
    }

    private func windowGrid(_ windowID: UUID) -> some View {
        let window = topology.windows.first { $0.id == windowID }
        let tiles = window.map(TerminalNavigationGrids.windowTiles) ?? []
        return TerminalNavigationTileGrid(tiles: tiles, menuWidth: width) { action in
            switch action {
            case .goTo:
                onClose(); topology.selectWindow(windowID)
            case .rename:
                guard let field = window?.renameField else { return }
                renameText = field.name
                rename = RenameRequest(
                    target: .window(windowID), title: "Rename \(topology.windowNoun.singular)", placeholder: field.placeholder
                )
            case .splitRight, .splitDown:
                onClose(); topology.selectWindow(windowID); topology.splitPane(windowID, action == .splitDown)
            case .layout:
                level = .layout(windowID: windowID)
            case .move:
                guard let window, let index = window.index else { return }
                moveText = ""
                windowMove = WindowMoveRequest(windowID: windowID, index: index, name: window.name)
            case .close:
                askClose(.window(windowID), window?.closeConfirmation)
            default:
                break
            }
        }
    }

    private func sessionGrid(_ serverID: SavedServer.ID, _ route: TerminalNavigationSession.Route) -> some View {
        let session = session(route, on: serverID)
        let tiles = session.map { TerminalNavigationGrids.sessionTiles($0, otherClients: otherClients) } ?? []
        return TerminalNavigationTileGrid(tiles: tiles, menuWidth: width) { action in
            guard let session else { return }
            switch action {
            case .goTo:
                onClose(); if !session.isCurrent { context.openSession(route) }
            case .rename:
                renameText = session.name
                rename = RenameRequest(target: .session(route), title: "Rename Session", placeholder: "Session name")
            case .newWindow:
                onClose(); topology.createWindow()
            case .detachOthers:
                Task {
                    await topology.detachOtherClients()
                    otherClients = await topology.otherClientCount()
                }
            case .close:
                close = CloseRequest(target: .session, confirmation: GhosttyCloseConfirmation(
                    title: "Close Session?",
                    message: "This will close \(session.name) and every window in it.",
                    action: "Close Session"
                ))
            default:
                break
            }
        }
        // Detach Others waits on tmux's count of the session's other clients; only the session on screen has any.
        .task(id: route) {
            otherClients = nil
            guard session?.isCurrent == true else { return }
            otherClients = await topology.otherClientCount()
        }
    }

    private func session(_ route: TerminalNavigationSession.Route, on serverID: SavedServer.ID) -> TerminalNavigationSession? {
        context.sessions(serverID).first { $0.id == route }
    }

    private func layoutGrid(_ windowID: UUID) -> some View {
        TerminalNavigationTileGrid(tiles: TerminalNavigationGrids.layoutTiles, menuWidth: width) { action in
            guard case .preset(let preset) = action else { return }
            onClose(); topology.selectWindow(windowID); topology.selectLayout(windowID, preset)
        }
    }

    // MARK: Actions

    private func windowName(_ id: UUID) -> String {
        topology.windows.first { $0.id == id }?.name ?? topology.windowNoun.singular
    }

    /// The session on screen counts its live windows; the others, what their server's list said.
    private func sessionWindowCount(_ session: TerminalNavigationSession) -> Int? {
        session.isCurrent ? topology.windows.count : session.windowCount
    }

    private func windowNounWord(_ count: Int) -> String {
        (count == 1 ? topology.windowNoun.singular : topology.windowNoun.plural).lowercased()
    }

    private func askClose(_ target: CloseRequest.Target, _ confirmation: GhosttyCloseConfirmation?) {
        if let confirmation {
            close = CloseRequest(target: target, confirmation: confirmation)
        } else {
            performClose(target)
        }
    }

    private func performClose(_ target: CloseRequest.Target) {
        switch target {
        case .window(let id):
            topology.closeWindow(id)
            level = .windows
        case .pane(let id, let windowID):
            topology.closePane(id, windowID)
            level = .panes(windowID: windowID)
        case .session:
            // Its terminal closes with it, and the menu with the terminal.
            onClose(); topology.closeSession()
        }
    }

    private func moveTarget(_ request: MoveRequest) -> TerminalNavigationPaneMoveTarget? {
        TerminalNavigationMove.paneTarget(moveText, moving: request.paneID, windows: topology.windows, panes: topology.panes)
    }

    /// Joins the pane to the window W:P names, then shows its grid there: at once if the pane is already in that
    /// window, else that window's panes until it is, so the menu never shows a pane's grid in a window it isn't in.
    private func commitMove(_ request: MoveRequest) {
        guard let target = moveTarget(request) else { return }
        move = nil
        // Nothing sent, nothing to wait for: the menu stays on the pane's grid.
        guard topology.movePane(request.paneID, target.paneID) else { return }
        if topology.panes(target.windowID).contains(where: { $0.id == request.paneID }) {
            level = .pane(windowID: target.windowID, paneID: request.paneID)
        } else {
            // The level first, so leaving the old one doesn't clear the move set after it.
            level = .panes(windowID: target.windowID)
            isPendingMoveExpired = false
            pendingMove = TerminalNavigationPendingPaneMove(
                paneID: request.paneID, sourceWindowID: request.windowID, targetWindowID: target.windowID,
                failuresAtRequest: topology.paneMoveFailures
            )
        }
    }

    private func windowMoveTarget(_ request: WindowMoveRequest) -> TerminalNavigationWindowMove? {
        TerminalNavigationMove.windowTarget(moveText, moving: request.windowID, windows: topology.windows)
    }

    /// Moves the window, or swaps it with the window that has the number. tmux keeps the window's id, so the menu
    /// stays on its grid, whose number follows once the titles are read again; a refusal leaves it where it was.
    private func commitWindowMove(_ request: WindowMoveRequest) {
        guard let target = windowMoveTarget(request) else { return }
        windowMove = nil
        topology.moveWindow(request.windowID, target)
    }

    private func commitRename() {
        guard let request = rename else { return }
        let name = TerminalRenameField.trimmed(renameText)
        rename = nil
        guard TerminalRenameField.accepts(name) else {
            VoiceMuxLog.info(.ui, "rename.refused")
            return
        }
        switch request.target {
        case .window(let id): topology.renameWindow(id, name)
        case .pane(let id): topology.renamePane(id, name)
        case .session(let route):
            Task {
                guard let renamed = await topology.renameSession(name) else { return }
                context.sessionRenamed(route, renamed)
            }
        }
    }
}

// MARK: - Rows

enum TerminalNavigationIndicator: Equatable {
    case connected
    /// A pane's agent, its dot colored by its state.
    case agent(TerminalPaneAgentState)
}

/// How a list row's swipe settles: open on its Edit button, or closed. Only a mostly sideways drag counts, so a
/// drag up or down scrolls the list instead.
struct TerminalNavigationSwipe {
    /// How far a row opens on its Edit button: as wide as Home's swipe actions, which the system draws as a 50-point
    /// circle with 10 points either side from iOS 26 and as a 74-point column before it.
    static var editWidth: CGFloat {
        if #available(iOS 26.0, *) { 70 } else { 74 }
    }
    /// The Edit button's circle from iOS 26, as the system draws Home's.
    static let editCircleDiameter: CGFloat = 50
    /// How far a drag goes left to open a row, or right to close an open one.
    static let threshold: CGFloat = 40

    /// Whether a drag is mostly sideways.
    static func isHorizontal(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height) * 1.5
    }

    /// Where a row rests after a drag of `translation`: `-editWidth` (open) or 0 (closed).
    static func settledOffset(translation: CGSize, wasOpen: Bool) -> CGFloat {
        if isHorizontal(translation), translation.width <= -threshold { return -editWidth }
        if wasOpen, translation.width < threshold { return -editWidth }
        return 0
    }
}

extension View {
    /// A list row that a swipe left opens on an Edit button, which calls `onEdit`. `editingRowID` is the one row
    /// open in the list, so opening this one closes any other; a tap on the open row closes it. `rowID` names the
    /// row by its object's id, not its name, since rows can share a name; `identifier` is its accessibility one.
    func terminalNavigationSwipe(
        rowID: String,
        identifier: String,
        editingRowID: Binding<String?>,
        onEdit: @escaping () -> Void
    ) -> some View {
        modifier(TerminalNavigationSwipeModifier(
            rowID: rowID, identifier: identifier, editingRowID: editingRowID, onEdit: onEdit
        ))
    }
}

private struct TerminalNavigationSwipeModifier: ViewModifier {
    let rowID: String
    let identifier: String
    @Binding var editingRowID: String?
    let onEdit: () -> Void

    /// How far a sideways drag under way has gone; nil with none.
    @State private var dragWidth: CGFloat?
    @Environment(\.voicemuxAppTheme) private var theme

    private var isOpen: Bool { editingRowID == rowID }

    private var offset: CGFloat {
        let resting = isOpen ? -TerminalNavigationSwipe.editWidth : 0
        guard let dragWidth else { return resting }
        return min(0, max(-TerminalNavigationSwipe.editWidth, resting + dragWidth))
    }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            // While open, a tap on the row closes it rather than going anywhere.
            .overlay {
                if isOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .trailing) {
                if offset < 0 {
                    editButton
                        .frame(width: -offset, alignment: .leading)
                        .clipped()
                }
            }
            .clipped()
            .animation(.snappy(duration: 0.2), value: isOpen)
            // A UIKit pan that starts only sideways: a SwiftUI drag on the row, even a simultaneous one, keeps the
            // list from scrolling on iOS 18.
            .gesture(TerminalNavigationSidewaysPan(
                onChange: { dragWidth = $0.width },
                onEnd: { translation in
                    dragWidth = nil
                    guard let translation else { return }
                    let settled = TerminalNavigationSwipe.settledOffset(translation: translation, wasOpen: isOpen)
                    if settled < 0 {
                        editingRowID = rowID
                    } else if isOpen {
                        editingRowID = nil
                    }
                }
            ))
    }

    /// Home's swipe buttons' accent, from the same source.
    private var accent: Color { theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill }

    /// Drawn as the system draws Home's swipe buttons: the glyph alone, in white on the accent, in a circle from
    /// iOS 26 and filling the row's height before it.
    private var editButton: some View {
        Button {
            close()
            onEdit()
        } label: {
            Group {
                if #available(iOS 26.0, *) {
                    Image(systemName: "pencil")
                        .font(.system(size: 17))
                        .frame(
                            width: TerminalNavigationSwipe.editCircleDiameter,
                            height: TerminalNavigationSwipe.editCircleDiameter
                        )
                        .background { Circle().fill(accent) }
                } else {
                    Image(systemName: "pencil")
                        .font(.system(size: 22))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Square: a bare color would take the menu card's rounded shape.
                        .background { Rectangle().fill(accent) }
                }
            }
            .foregroundStyle(.white)
            .frame(width: TerminalNavigationSwipe.editWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Edit")
        .accessibilityIdentifier("\(identifier).edit")
    }

    private func close() {
        if isOpen { editingRowID = nil }
    }
}

/// A pan that begins only when it starts mostly sideways, so a drag up or down goes to the scroll view around it.
/// `onEnd` gets the pan's last translation, or nil when it was cancelled.
private struct TerminalNavigationSidewaysPan: UIGestureRecognizerRepresentable {
    let onChange: (CGSize) -> Void
    let onEnd: (CGSize?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let point = recognizer.translation(in: recognizer.view)
        let translation = CGSize(width: point.x, height: point.y)
        switch recognizer.state {
        case .began, .changed: onChange(translation)
        case .ended: onEnd(translation)
        case .cancelled, .failed: onEnd(nil)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return TerminalNavigationSwipe.isHorizontal(CGSize(width: velocity.x, height: velocity.y))
        }
    }
}

/// A row with two targets: the leading icon goes there now, the title opens the level under it.
private struct TerminalNavigationRow: View {
    @Environment(\.voicemuxAppTheme) private var theme
    let identifier: String
    let title: String
    /// tmux's number for the row, padded to its list's column ("\u{2007}9:"); nil draws no column.
    var index: String? = nil
    /// The row has no number, so `index` is an invisible stand-in that keeps the column's width.
    var indexIsBlank = false
    /// The same number, unpadded, for the accessibility label.
    var number: Int? = nil
    let detail: String?
    let isCurrent: Bool
    let indicator: TerminalNavigationIndicator?
    let hasChildren: Bool
    /// One line each for the name and its detail, cut short with "…"; otherwise the name wraps.
    var clampsText = false
    var isEnabled = true
    /// Whether the current row is highlighted: the session, window and pane are; a server has its dot.
    var highlightsCurrent = true
    /// A window's agents, as dots after its detail.
    var agentDots: TerminalNavigationAgentDots? = nil
    let onConnect: () -> Void
    let onOpen: () -> Void
    /// Opens the row's action grid, as its Edit button does: VoiceOver's way to it, since it can't swipe a row.
    var onEdit: (() -> Void)? = nil

    private var accent: Color { theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill }

    /// The detail's ink. On the highlighted row it's a little stronger than the secondary ink, which reads at
    /// 4.4:1 on Latte's highlight; 62% of the primary ink gives 5.5:1 there and over 5:1 in the dark themes.
    private var detailStyle: AnyShapeStyle {
        isCurrent && highlightsCurrent ? AnyShapeStyle(Color.primary.opacity(0.62)) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onConnect) {
                Image(systemName: "arrow.right.to.line")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: TerminalNavigationMenu.iconColumn)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Go to \(title)")
            .accessibilityIdentifier("\(identifier).connect")

            // Always laid out, so every title starts at the same x with or without an indicator.
            // Centered between the go-to arrow's glyph and the title (which starts 6 pt in), not in its column.
            indicatorView
                .frame(width: index == nil ? TerminalNavigationMenu.indicatorColumn : Self.indicatorColumnBesideIndex)
                .offset(x: -5)

            // The detail sits under the name. The indicator before them and the chevron after them stay put.
            HStack(spacing: 4) {
                if let index {
                    Text(index)
                        .font(VoiceMuxFont.font(.body, weight: isCurrent ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .opacity(indexIsBlank ? 0 : 0.7)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, -3)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(VoiceMuxFont.font(.body, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(clampsText ? 1 : nil)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: !clampsText)
                    if let detail, let agentDots {
                        // Never wraps or shortens: the name above gives way instead.
                        HStack(spacing: 6) {
                            Text(detail)
                                .font(VoiceMuxFont.font(.footnote))
                                .foregroundStyle(detailStyle)
                            TerminalNavigationAgentDotsView(dots: agentDots)
                        }
                        .lineLimit(1)
                        .fixedSize()
                    } else if let detail {
                        Text(detail)
                            .font(VoiceMuxFont.font(.footnote))
                            .foregroundStyle(detailStyle)
                            .lineLimit(1)
                            // A long path keeps its start and its last folder.
                            .truncationMode(.middle)
                    }
                }
                .padding(.leading, index == nil ? 6 : 4)
                .padding(.trailing, 4)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                if hasChildren {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.trailing, 16)
            .frame(minHeight: TerminalNavigationMenu.rowHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityValue(isCurrent ? "Current" : "")
            .accessibilityAction { onOpen() }
            .accessibilityActions {
                if let onEdit { Button("Edit", action: onEdit) }
            }
            .accessibilityIdentifier(identifier)
        }
        .fixedSize(horizontal: false, vertical: true)
        // The session, window and pane the user is on, square to the menu's edges: a bare color takes the
        // container's shape, and the menu's backing and glass make that its rounded card.
        .background {
            // The theme's accent: the system accent colour is iOS blue whatever the theme.
            if isCurrent && highlightsCurrent { Rectangle().fill(accent.opacity(0.14)) }
        }
        .background { if isCurrent { Color.clear.id(Self.currentAnchor) } }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .overlay(alignment: .top) { TerminalNavigationDivider() }
    }

    /// The name, and with agents, the detail and what the agents are doing: "logs, 4 panes, 1 agent needs
    /// attention, 2 working, 1 idle".
    private var accessibilityTitle: String {
        let name = number.map { "\($0): \(title)" } ?? title
        guard let agentDots else { return name }
        return [name, detail, agentDots.accessibilityText].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder
    private var indicatorView: some View {
        switch indicator {
        case .connected:
            Circle().fill(Color.green).frame(width: 8, height: 8)
                .accessibilityLabel("Connected")
        case .agent(let state):
            // The colors of the tmux window navigator's dots (prefix+w).
            Circle().fill(Self.color(state)).frame(width: 8, height: 8)
                .accessibilityLabel(Self.label(state))
        case nil:
            Color.clear
        }
    }
}

extension TerminalNavigationRow {
    /// The indicator's column when a number follows it, narrower so the number sits near the go-to arrow.
    static let indicatorColumnBesideIndex: CGFloat = 12
    /// The scroll anchor on the current row, which the menu scrolls into view.
    static let currentAnchor = "terminal.navigation.current"

    static func color(_ state: TerminalPaneAgentState) -> Color {
        switch state {
        case .idle: Color.gray
        case .working: Color.green
        case .needsAttention: Color.orange
        }
    }

    static func label(_ state: TerminalPaneAgentState) -> String {
        switch state {
        case .idle: "Agent idle"
        case .working: "Agent working"
        case .needsAttention: "Agent needs attention"
        }
    }
}

/// A window's agent dots: the pane rows' indicator, 8 pt and 4 pt apart, then "+N" for any past the cap.
private struct TerminalNavigationAgentDotsView: View {
    let dots: TerminalNavigationAgentDots

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(dots.shown.enumerated()), id: \.offset) { _, state in
                Circle().fill(TerminalNavigationRow.color(state)).frame(width: 8, height: 8)
            }
            if dots.more > 0 {
                Text("+\(dots.more)")
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A row with only a centred glyph, as the + that adds a session or a window.
private struct TerminalNavigationCenteredRow<Glyph: View>: View {
    let identifier: String
    let label: String
    @ViewBuilder let glyph: () -> Glyph
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            glyph()
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity)
                .frame(height: TerminalNavigationMenu.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .overlay(alignment: .top) { TerminalNavigationDivider(inset: 0) }
    }
}

/// The two ways to add a pane to the window, side by side and always shown.
private struct TerminalNavigationSplitRow: View {
    let onSplitRight: () -> Void
    let onSplitDown: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            direction("rectangle.split.2x1", label: "Split Right", identifier: "terminal.navigation.split-right", action: onSplitRight)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5)
            direction("rectangle.split.1x2", label: "Split Down", identifier: "terminal.navigation.split-down", action: onSplitDown)
        }
        .frame(height: TerminalNavigationMenu.rowHeight)
        .overlay(alignment: .top) { TerminalNavigationDivider(inset: 0) }
    }

    private func direction(_ systemImage: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .font(VoiceMuxFont.font(.subheadline, weight: .medium))
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity)
                .frame(height: TerminalNavigationMenu.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

private struct TerminalNavigationDivider: View {
    var inset: CGFloat = TerminalNavigationMenu.iconColumn

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}
