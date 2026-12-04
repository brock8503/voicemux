#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// A tmux server for UI tests that answers what the client asks, so windows and panes can come and go:
/// `new-window`, `select-window`, `select-pane`, `resize-pane` (its zoom), `kill-pane`, `kill-window` and
/// `rename-window` change its windows and send the notifications tmux would. Every other command succeeds with no
/// output.
///
/// `DeterministicTmuxControlTransport` replays one fixed attach and answers nothing after it; this one is for
/// tests that need the topology to change.
actor SimulatedTmuxControlTransport: TmuxControlTransport {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var server: SimulatedTmuxServer
    private var started = false

    init(server: SimulatedTmuxServer) {
        self.server = server
        (receivedBytes, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !started else { return }
        started = true
        // Only a server set to drop its connection is reconnected to; any other is new each time, as when every
        // test starts its own.
        let connection = server.dropAfter == nil ? (number: 1, hasPrinted: false) : Self.history.connect()
        // A reconnect finds the panes holding what they printed before, and reads it with capture-pane.
        server.hasPrinted = connection.hasPrinted
        if connection.number > 1 {
            // A reconnect takes a moment, as over a network, and finds what the panes printed while it was away.
            server.scrollbackLines += server.linesPrintedWhileAway
            try? await Task.sleep(for: .seconds(3))
        }
        continuation.yield(Data(server.greeting.utf8))
        if connection.number > 1, let wide = server.reconnectColumns {
            // Another client owns the window's size when this one comes back, then this one's size returns.
            let columns = server.columns
            server.columns = wide
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                self.yield(self.resize(to: columns))
            }
        }
        if connection.number > 1, server.historyComesLate {
            server.isHistoryShort = true
        }
        if connection.number > 1, server.disturbsAfterReconnect {
            // As the window goes back to this client's size: tmux pauses a pane that fell behind, which the
            // client recaptures, and the pane's program redraws its last lines (erasing and printing them
            // again, as Ink does), a few times over the next moments.
            let disturbances = server.disturbancesAfterReconnect
            let lateBy: Duration = server.historyComesLate ? .seconds(3) : .zero
            Task {
                // Late history comes a while after the new screen first draws, as from a slow server.
                try? await Task.sleep(for: lateBy)
                for (delay, text) in disturbances {
                    try? await Task.sleep(for: delay)
                    // The whole history is there by the recapture the first pause makes.
                    self.completeHistory()
                    self.yield(text)
                }
            }
        }
        if connection.number == 1, let dropAfter = server.dropAfter {
            Task {
                try? await Task.sleep(for: dropAfter)
                self.drop()
            }
        }
        // Output tmux would send once the panes are on screen; sent late, as a shell's would be, so the
        // client has a terminal for each pane by then. Only the first connection's panes print it.
        let output = server.scrollbackOutput
        guard !output.isEmpty, !connection.hasPrinted else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.yield(output)
            Self.history.markPrinted()
        }
    }

    private func resize(to columns: Int) -> String {
        server.resizeWindows(to: columns)
    }

    /// The connection goes, as a network drop does: the stream ends with an error and tmux keeps running.
    private func drop() {
        continuation.finish(throwing: SimulatedDrop())
    }

    private struct SimulatedDrop: LocalizedError {
        var errorDescription: String? { "The simulated connection dropped." }
    }

    /// What the simulated tmux server has done across this process's connections to it.
    private static let history = ConnectionHistory()

    private final class ConnectionHistory: @unchecked Sendable {
        private let lock = NSLock()
        private var connections = 0
        private var printed = false

        func connect() -> (number: Int, hasPrinted: Bool) {
            lock.withLock {
                connections += 1
                return (connections, printed)
            }
        }

        func markPrinted() {
            lock.withLock { printed = true }
        }
    }

    /// Late history is all there now (`SimulatedTmuxServer.historyComesLate`).
    private func completeHistory() {
        server.isHistoryShort = false
    }

    private func yield(_ text: String) {
        continuation.yield(Data(text.utf8))
    }

    func send(_ data: Data) async throws {
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line == TmuxControlClientExit.command {
                continuation.finish()
                return
            }
            let answer = server.answer(String(line))
            continuation.yield(Data(answer.utf8))
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }
}

/// The windows and panes of one tmux session, and what tmux answers each control-mode command with.
/// Windows are 83x44; a window has one pane, or two side by side, and a window of two can be zoomed on one.
struct SimulatedTmuxServer: Sendable {
    struct Window: Sendable, Decodable {
        var id: UInt64
        var index: Int
        var name: String
        var panes: [UInt64]
        /// Zoomed on its active pane, which then fills the window. Windows start unzoomed; the client zooms them.
        var zoomed = false

        private enum CodingKeys: String, CodingKey {
            case id, index, name, panes
        }
    }

    private(set) var windows: [Window]
    /// The session's name, as tmux reports it on attach.
    var sessionName = "main"
    /// Lines each pane prints after the client attaches, so a test has history to scroll through.
    var scrollbackLines = 0
    /// Whether the app zooms windows of several panes by default, as on a phone, instead of showing them whole.
    var zoomsMultipaneWindows = false
    /// How long the first connection lasts before it drops, as a network drop does; nil keeps it.
    var dropAfter: Duration?
    /// Lines each pane prints while that connection is down, which a reconnect finds below the rest.
    var linesPrintedWhileAway = 0
    /// After a reconnect, panes are paused and recaptured and redraw their last lines.
    var disturbsAfterReconnect = false
    /// After a reconnect, the panes' history comes late: until the disturbances' recapture, a history capture
    /// returns only its last `lateHistoryTail` lines, as a slow server's first capture can.
    var historyComesLate = false
    static let lateHistoryTail = 10
    /// The windows' width.
    var columns = 83
    /// The width the windows have when a client reconnects (another client's), until this one's returns.
    var reconnectColumns: Int?
    /// How long each printed line is; longer than `columns`, it wraps.
    var lineWidth: Int?

    /// What `disturbsAfterReconnect` sends, each after the delay before it: a pause of every pane, then each
    /// pane's last two lines erased and printed again, three times. The panes end as they were.
    var disturbancesAfterReconnect: [(Duration, String)] {
        let panes = windows.flatMap(\.panes)
        let pause = panes.map { "%pause %\($0)\n" }.joined()
        let redraw = panes.map { pane in
            let last = [scrollbackLines - 1, scrollbackLines].map { line($0, of: pane) }
            // As Ink does: up over every row the last frame took at this width, erasing each, then print it again.
            let rows = last.map { ($0.count + columns - 1) / columns }.reduce(0, +)
            let erase = String(repeating: "\\033[2K\\033[1A", count: rows) + "\\033[2K\\033[G"
            return "%output %\(pane) " + erase + last.map { $0 + "\\015\\012" }.joined() + "\n"
        }.joined()
        return [(.milliseconds(500), pause + redraw), (.milliseconds(80), redraw), (.milliseconds(220), redraw)]
    }

    /// The panes printed their scrollback on an earlier connection, so it is their history now, which
    /// capture-pane returns.
    var hasPrinted = false
    /// History captures return only the last `lateHistoryTail` lines (`historyComesLate`).
    var isHistoryShort = false
    /// The window on screen, by id.
    private(set) var activeWindow: UInt64
    private var activePanes: [UInt64: UInt64] = [:]
    private var commandNumber = 1

    /// The session `windows` describes, the first one active.
    init(windows: [Window]) {
        self.windows = windows
        activeWindow = windows.first?.id ?? 0
    }

    /// The server `VOICEMUX_UI_TEST_TMUX_WINDOWS` describes as JSON, for example
    /// `[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]`.
    init?(environment: [String: String]) {
        guard let json = environment["VOICEMUX_UI_TEST_TMUX_WINDOWS"],
              let windows = try? JSONDecoder().decode([Window].self, from: Data(json.utf8)),
              !windows.isEmpty
        else { return nil }
        self.init(windows: windows)
        scrollbackLines = environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"].flatMap(Int.init) ?? 0
        zoomsMultipaneWindows = environment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] == "1"
        dropAfter = environment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"].flatMap(Double.init).map { .seconds($0) }
        linesPrintedWhileAway = environment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"].flatMap(Int.init) ?? 0
        disturbsAfterReconnect = environment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] == "1"
        historyComesLate = environment["VOICEMUX_UI_TEST_TMUX_LATE_HISTORY"] == "1"
        reconnectColumns = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"].flatMap(Int.init)
        lineWidth = environment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"].flatMap(Int.init)
    }

    /// The `number`th line `pane` prints: it names both, then runs to `lineWidth` when that is set, with the
    /// line's number all along it, so every row it wraps to is its own.
    func line(_ number: Int, of pane: UInt64) -> String {
        let text = "pane \(pane) line \(number)"
        guard let lineWidth, lineWidth > text.count else { return text }
        let words = " more of line \(number)"
        return String((text + String(repeating: words, count: lineWidth / words.count + 1)).prefix(lineWidth))
    }

    /// `%output` for `scrollbackLines` numbered lines in every pane, each naming its pane.
    var scrollbackOutput: String {
        guard scrollbackLines > 0 else { return "" }
        return windows.flatMap(\.panes).map { pane in
            "%output %\(pane) " + (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() + "\n"
        }.joined()
    }

    /// What tmux sends a client as it attaches.
    var greeting: String { "%begin 1 1 0\n%end 1 1 0\n%session-changed $42 \(sessionName)\n" }

    /// The answer to one command line: a reply block for each of its `;`-separated commands, each after the
    /// notifications its change makes.
    mutating func answer(_ line: String) -> String {
        line.components(separatedBy: " ; ").map { command in
            let (notifications, output) = run(command.trimmingCharacters(in: .whitespaces))
            commandNumber += 1
            return notifications + "%begin 1 \(commandNumber) 1\n" + output + "%end 1 \(commandNumber) 1\n"
        }.joined()
    }

    // MARK: Commands

    private mutating func run(_ command: String) -> (notifications: String, output: String) {
        let words = command.split(separator: " ").map(String.init)
        switch words.first {
        case "display-message" where command.contains("#{version}"):
            return ("", "3.1\n")
        case "list-windows" where command.contains("#{window_layout}"):
            return ("", windows.map(windowRecord).joined())
        case "list-windows" where command.contains("#{window_zoomed_flag}"):
            return ("", windows.map { "@\($0.id) \(isZoomed($0) ? 1 : 0) \n" }.joined())
        case "list-windows" where command.contains("#{window_index}"):
            return ("", windows.map { "@\($0.id) \($0.index)\n" }.joined())
        case "list-panes" where command.contains("#{pane_title}"):
            // The navigation menu's titles query: each pane at a shell prompt, with no agent.
            return ("", windows.flatMap(\.panes).map { "%\($0)\t\tzsh\n" }.joined())
        case "list-panes" where command.contains("-F '#{pane_id};#{pane_current_command};#{pane_current_path}'"):
            // GhosttyKit's metadata refresh for a window's panes: each at a shell prompt in the home folder.
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap(\.panes).map { "%\($0);zsh;/home/demo\n" }.joined())
        case "capture-pane" where hasPrinted && scrollbackLines > 0:
            return ("", capture(words))
        case "list-panes":
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap { window in window.panes.map { paneRecord($0, in: window) } }.joined())
        case "new-window":
            return (newWindow(named: name(in: command)), "")
        case "select-window":
            return (target(words, "@").map { select($0) } ?? "", "")
        case "select-pane":
            // tmux keeps a zoomed window zoomed, on the newly selected pane, only with -Z.
            return (target(words, "%").map { selectPane($0, keepingZoom: words.contains("-Z")) } ?? "", "")
        case "resize-pane":
            return (resizePane(words), "")
        case "kill-pane":
            return (target(words, "%").map { killPane($0) } ?? "", "")
        case "kill-window":
            return (target(words, "@").map { killWindow($0) } ?? "", "")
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

    /// A pane that printed `scrollbackLines` lines, each with CR LF, has the last 43 on screen above the empty
    /// line the cursor waits on; the rest are its history. `-S -<n> -E -1` reads the last n history lines (`-S -`
    /// all of them), `-a` the alternate screen's saved one (none), `-P` pending output (none), and a plain
    /// capture the screen.
    private func capture(_ words: [String]) -> String {
        guard let pane = target(words, "%") else { return "" }
        let screenRows = 44
        let lines = printedRows(of: pane)
        let onScreen = Array(lines.suffix(screenRows - 1)) + [""]
        let history = Array(lines.dropLast(screenRows - 1))
        if words.contains("-a") || words.contains("-P") { return "" }
        guard words.contains("-E") else { return onScreen.map { $0 + "\n" }.joined() }
        var shown = isHistoryShort ? Array(history.suffix(Self.lateHistoryTail)) : history
        if let start = words.firstIndex(of: "-S"), start + 1 < words.count,
           let limit = Int(words[start + 1].dropFirst()), words[start + 1] != "-" {
            shown = Array(shown.suffix(limit))
        }
        return shown.map { $0 + "\n" }.joined()
    }

    /// The pane's printed lines as rows of the windows' width, as tmux wraps them.
    private func printedRows(of pane: UInt64) -> [String] {
        (1...scrollbackLines).flatMap { number -> [String] in
            let characters = Array(line(number, of: pane))
            return stride(from: 0, to: characters.count, by: columns).map {
                String(characters[$0..<min($0 + columns, characters.count)])
            }
        }
    }

    /// Every window to `columns` wide, with the `%layout-change` tmux sends for each.
    mutating func resizeWindows(to columns: Int) -> String {
        self.columns = columns
        return windows.map(layoutChange).joined()
    }

    private mutating func newWindow(named name: String?) -> String {
        let id = (windows.map(\.id).max() ?? 0) + 1
        let pane = (windows.flatMap(\.panes).max() ?? 0) + 1
        let index = (windows.map(\.index).max() ?? -1) + 1
        windows.append(Window(id: id, index: index, name: name ?? "zsh", panes: [pane]))
        return "%window-add @\(id)\n" + select(id)
    }

    private mutating func select(_ window: UInt64) -> String {
        guard windows.contains(where: { $0.id == window }) else { return "" }
        activeWindow = window
        return "%session-window-changed $42 @\(window)\n"
    }

    private mutating func selectPane(_ pane: UInt64, keepingZoom: Bool = false) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        let wasZoomed = isZoomed(windows[index])
        let changed = activePane(of: windows[index]) != pane
        activePanes[windows[index].id] = pane
        if !keepingZoom { windows[index].zoomed = false }
        let window = windows[index]
        var notifications = select(window.id) + "%window-pane-changed @\(window.id) %\(pane)\n"
        if wasZoomed, changed || !keepingZoom { notifications += layoutChange(window) }
        return notifications
    }

    /// `resize-pane -t T` unzooms T's window; `resize-pane -Z -t T` toggles its zoom, on T when T is a pane.
    /// Other resizes leave the simulated layout as it is.
    private mutating func resizePane(_ words: [String]) -> String {
        let pane = target(words, "%")
        guard let index = windows.firstIndex(where: { window in
            pane.map { window.panes.contains($0) } ?? (target(words, "@") == window.id)
        }) else { return "" }
        let wasZoomed = isZoomed(windows[index])
        var notifications = ""
        if let pane, activePane(of: windows[index]) != pane {
            activePanes[windows[index].id] = pane
            notifications += "%window-pane-changed @\(windows[index].id) %\(pane)\n"
        }
        windows[index].zoomed = words.contains("-Z") ? !wasZoomed : false
        if isZoomed(windows[index]) != wasZoomed || (wasZoomed && !notifications.isEmpty) {
            notifications += layoutChange(windows[index])
        }
        return notifications
    }

    private mutating func killPane(_ pane: UInt64) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        windows[index].panes.removeAll { $0 == pane }
        let window = windows[index]
        if activePanes[window.id] == pane { activePanes[window.id] = nil }
        guard window.panes.isEmpty else { return layoutChange(window) }
        return killWindow(window.id)
    }

    private mutating func killWindow(_ window: UInt64) -> String {
        guard windows.contains(where: { $0.id == window }) else { return "" }
        windows.removeAll { $0.id == window }
        var notifications = "%window-close @\(window)\n"
        if activeWindow == window, let next = windows.first { notifications += select(next.id) }
        return notifications
    }

    // MARK: Records

    private func activePane(of window: Window) -> UInt64 {
        activePanes[window.id].flatMap { window.panes.contains($0) ? $0 : nil } ?? window.panes.first ?? 0
    }

    private func windowRecord(_ window: Window) -> String {
        let active = window.id == activeWindow ? 1 : 0
        return "$42 @\(window.id) \(active) %\(activePane(of: window)) \(columns) 44 \(layout(of: window)) \(visibleLayout(of: window)) \(window.name)\n"
    }

    /// A zoom only counts with a pane to hide; tmux unzooms a window left with one.
    private func isZoomed(_ window: Window) -> Bool {
        window.zoomed && window.panes.count > 1
    }

    /// The `%layout-change` tmux sends when `window`'s layout or zoom changes.
    private func layoutChange(_ window: Window) -> String {
        "%layout-change @\(window.id) \(layout(of: window)) \(visibleLayout(of: window)) *\(isZoomed(window) ? "Z" : "")\n"
    }

    /// The layout tmux shows: the whole window's, or the zoomed pane's alone, filling it.
    private func visibleLayout(of window: Window) -> String {
        guard isZoomed(window) else { return layout(of: window) }
        let body = "\(columns)x44,0,0,\(activePane(of: window))"
        return Self.checksum(body) + "," + body
    }

    /// A pane's state in the client's `list-panes -F` format, at a prompt. The zoomed pane fills its window.
    private func paneRecord(_ pane: UInt64, in window: Window) -> String {
        let fills = window.panes.count == 1 || (isZoomed(window) && activePane(of: window) == pane)
        let width = fills ? columns : 41
        // After printing its scrollback, the cursor waits on the bottom row and the rest is history.
        let printed = hasPrinted && scrollbackLines > 0
        let cursorY = printed ? 43 : 0
        let history = printed ? max(windows.isEmpty ? 0 : printedRows(of: pane).count - 43, 0) : 0
        return "%\(pane);\(width);44;0;\(cursorY);1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(history);0;43;8,16;zsh;/home/demo\n"
    }

    /// tmux's layout string for `window`: its one pane, or its first two side by side.
    private func layout(of window: Window) -> String {
        let body = if window.panes.count > 1 {
            "83x44,0,0{41x44,0,0,\(window.panes[0]),41x44,42,0,\(window.panes[1])}"
        } else {
            "\(columns)x44,0,0,\(window.panes.first ?? 0)"
        }
        return Self.checksum(body) + "," + body
    }

    /// tmux's `layout_checksum`.
    static func checksum(_ layout: String) -> String {
        var sum: UInt16 = 0
        for byte in layout.utf8 {
            sum = (sum >> 1) &+ ((sum & 1) << 15)
            sum = sum &+ UInt16(byte)
        }
        return String(format: "%04x", sum)
    }

    // MARK: Parsing

    /// The id after `-t` when it has `prefix`: `-t @2` is window 2, `-t %4` pane 4.
    private func target(_ words: [String], _ prefix: Character) -> UInt64? {
        guard let flag = words.firstIndex(of: "-t"), flag + 1 < words.count else { return nil }
        let value = words[flag + 1]
        guard value.first == prefix else { return nil }
        return UInt64(value.dropFirst())
    }

    /// The single-quoted name in `command` (`new-window -n 'tests'`), as `TmuxSessionController.literalName`
    /// quotes it.
    private func name(in command: String) -> String? {
        guard let open = command.firstIndex(of: "'"), let close = command.lastIndex(of: "'"), open < close else { return nil }
        return String(command[command.index(after: open)..<close])
            .replacingOccurrences(of: #"'\''"#, with: "'")
            .replacingOccurrences(of: "##", with: "#")
    }
}
#endif
