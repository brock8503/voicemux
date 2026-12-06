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
    /// The connection has ended, so the redraws that repeat stop.
    private var finished = false
    /// The panes have printed what they print on attach, so a redraw has something to reprint.
    private var panesHavePrinted = false
    /// Panes in the middle of a paced reprint, which the busy pane's streaming waits for.
    private var reprinting: Set<UInt64> = []
    /// Counts the windows' size changes; a reprint stops when a newer one starts its own.
    private var resizeGeneration = 0
    /// The first pane's shell has been set to run a command and bump `@voicemux-hist` (`historyBump`).
    private var historyBumpScheduled = false

    init(server: SimulatedTmuxServer) {
        self.server = server
        (receivedBytes, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !started else { return }
        started = true
        // Only a server set to drop its connection is reconnected to; any other is new each time, as when every
        // test starts its own.
        let isReconnectable = server.dropAfter != nil || server.abortAfter != nil
        let connection = isReconnectable ? Self.history.connect() : (number: 1, hasPrinted: false)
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
        if connection.number == 1, let abortAfter = server.abortAfter {
            Task {
                try? await Task.sleep(for: abortAfter)
                guard !self.finished else { return }
                self.yield(Self.protocolViolation)
            }
        }
        scheduleTimedRedraws()
        // Output tmux would send once the panes are on screen; sent late, as a shell's would be, so the
        // client has a terminal for each pane by then. Only the first connection's panes print it.
        guard !server.scrollbackOutput.isEmpty, !connection.hasPrinted else {
            startLiveRedraws()
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            // Made now, at the size the client has sent by then, which a path wrapped to the width needs.
            self.yield(self.server.scrollbackOutput)
            Self.history.markPrinted()
            // From now on the panes hold what they printed, as tmux's do: a recapture in this connection (after a
            // resize on the alternate screen, say) reads it back rather than finding the panes empty.
            self.server.hasPrinted = true
            self.startLiveRedraws()
        }
    }

    // MARK: Redraws

    /// The one-off redraws `SimulatedTmuxServer.Redraw` times from the attach: the busy pane's full clear, its
    /// switch to the alternate screen, and the wider second client.
    private func scheduleTimedRedraws() {
        let redraw = server.redraw
        if let clearAfter = redraw.clearAfter {
            Task {
                try? await Task.sleep(for: clearAfter)
                let pane = self.server.busyPane
                await self.play(self.server.reprint(of: [pane]), reprinting: [pane])
            }
        }
        if let alternateAfter = redraw.alternateAfter {
            Task {
                try? await Task.sleep(for: alternateAfter)
                guard !self.finished else { return }
                self.yield(self.server.enterAlternateScreen())
            }
        }
        if let alternateExitAfter = redraw.alternateExitAfter {
            Task {
                try? await Task.sleep(for: alternateExitAfter)
                guard !self.finished else { return }
                let exit = self.server.leaveAlternateScreen()
                if !exit.isEmpty { self.yield(exit) }
            }
        }
        if let wideClientAfter = redraw.wideClientAfter {
            Task {
                try? await Task.sleep(for: wideClientAfter)
                guard !self.finished else { return }
                let resizes = self.server.resizes
                self.yield(self.server.attachWideClient())
                if self.server.resizes != resizes { self.redrawAfterResize() }
            }
        }
    }

    /// The redraws that repeat for as long as the connection lasts, from once the panes have printed: the busy
    /// pane's streamed lines, its spinner and its straddling live region.
    private func startLiveRedraws() {
        panesHavePrinted = true
        let redraw = server.redraw
        if redraw.clearAfter != nil { repeatEvery(redraw.streamInterval, .stream) }
        if let fps = redraw.spinnerFPS { repeatEvery(.seconds(1) / fps, .spinner) }
        if redraw.straddleRows != nil { repeatEvery(redraw.straddleInterval, .straddle) }
    }

    /// A redraw that repeats.
    private enum LiveRedraw {
        case stream, spinner, straddle
    }

    /// Sends `redraw`'s next frame every `interval` until the connection ends. The streamed lines and the
    /// spinner wait while the busy pane reprints, as its program would.
    private func repeatEvery(_ interval: Duration, _ redraw: LiveRedraw) {
        Task {
            var tick = 0
            while !self.finished {
                let waits = self.reprinting.contains(self.server.busyPane)
                switch redraw {
                case .stream where !waits: self.yield(self.server.streamLine())
                case .spinner where !waits: self.yield(self.server.spinnerFrame(tick))
                case .straddle: self.yield(self.server.straddleFrame(tick))
                default: break
                }
                tick += 1
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// The panes redraw for the windows' new size (`SimulatedTmuxServer.redrawAfterResize()`), unless they
    /// have not printed yet or the size changes again first.
    private func redrawAfterResize() {
        resizeGeneration += 1
        let generation = resizeGeneration
        guard panesHavePrinted else { return }
        Task {
            try? await Task.sleep(for: self.server.redraw.redrawDelay)
            guard generation == self.resizeGeneration else { return }
            // Worked out now, so the lines streamed meanwhile are in it.
            var redraws = self.server.redrawAfterResize()
            guard !redraws.isEmpty else { return }
            redraws[0].0 = .zero
            let panes = Set(self.server.windows.flatMap(\.panes))
            await self.play(redraws, reprinting: panes, resizeGeneration: generation)
        }
    }

    /// Sends each of `parts` after the delay before it, with `panes` marked as reprinting until the last, and
    /// stops early when the connection ends or, for a resize's redraw, when the size changes again.
    private func play(
        _ parts: [(Duration, String)],
        reprinting panes: Set<UInt64>,
        resizeGeneration generation: Int? = nil
    ) async {
        reprinting.formUnion(panes)
        defer { reprinting.subtract(panes) }
        for (delay, text) in parts {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !finished, generation.map({ $0 == resizeGeneration }) ?? true else { return }
            if !text.isEmpty { yield(text) }
        }
    }

    private func resize(to columns: Int) -> String {
        server.resizeWindows(to: columns)
    }

    /// The connection goes, as a network drop does: the stream ends with an error and tmux keeps running.
    private func drop() {
        finished = true
        continuation.finish(throwing: SimulatedDrop())
    }

    /// A line no tmux sends: control mode puts everything in a notification or a block.
    static let protocolViolation = "not control mode\n"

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
                finished = true
                continuation.finish()
                return
            }
            for command in line.components(separatedBy: " ; ") {
                guard let input = SimulatedTmuxServer.sentInput(in: command) else { continue }
                Task { @MainActor in SimulatedTmuxInputProbe.shared.append(input) }
            }
            let resizes = server.resizes
            let answer = server.answer(String(line))
            continuation.yield(Data(answer.utf8))
            if server.resizes != resizes { redrawAfterResize() }
            if line.contains("refresh-client -B '\(TmuxShellHistoryMonitor.subscriptionName):") { scheduleHistoryBump() }
        }
    }

    /// One server and session for every connection, as a reconnect to the same tmux finds.
    func serverIdentity() async -> TmuxServerIdentity? {
        SimulatedTmuxServer.identity
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        finished = true
        continuation.finish()
    }

    /// Once the client follows `@voicemux-hist`: after `historyBump`'s delay the first pane's shell, as with the
    /// plugin's prompt hook, runs its command, which joins the simulated history, and bumps the option.
    private func scheduleHistoryBump() {
        guard let bump = server.historyBump, !historyBumpScheduled,
              let window = server.windows.first, let pane = window.panes.first
        else { return }
        historyBumpScheduled = true
        Task {
            try? await Task.sleep(for: bump.after)
            guard !self.finished else { return }
            SimulatedShellHistoryLog.shared.append(bump.command)
            self.yield(
                "%subscription-changed \(TmuxShellHistoryMonitor.subscriptionName) $42 @\(window.id) \(window.index) "
                    + "%\(pane) : %\(pane) 4242-1\n"
            )
        }
    }
}

/// Commands the simulated server's shells ran after the attach (`SimulatedTmuxServer.historyBump`), which the UI
/// tests' history reader lists after the ones it was given.
final class SimulatedShellHistoryLog: @unchecked Sendable {
    static let shared = SimulatedShellHistoryLog()
    private let lock = NSLock()
    private var commands: [String] = []

    func append(_ command: String) { lock.withLock { commands.append(command) } }
    var all: [String] { lock.withLock { commands } }
}

/// What a tmux server holds for all its clients: its global environment and server options. Two simulated clients
/// given one store see each other's.
final class SimulatedTmuxServerStore: @unchecked Sendable {
    private let lock = NSLock()
    private var environment: [String: String] = [:]
    private var serverOptions: [String: String] = [:]

    func setEnvironment(_ name: String, _ value: String) { lock.withLock { environment[name] = value } }
    func environment(_ name: String) -> String? { lock.withLock { environment[name] } }
    func setServerOption(_ name: String, _ value: String?) { lock.withLock { serverOptions[name] = value } }
    var allServerOptions: [String: String] { lock.withLock { serverOptions } }
}

/// The windows and panes of one tmux session, and what tmux answers each control-mode command with.
/// Windows start 83x44; a window has one pane, or two side by side, and a window of two can be zoomed on one.
/// A server that follows the client's size (`followsClientSize`) takes the size each `refresh-client -C` sends.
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
    /// This client's name, as `#{client_name}` gives it: a control client's tty.
    var clientName = "/dev/pts/0"
    /// The server's environment and server options, shared by every client given the same store.
    var store = SimulatedTmuxServerStore()
    /// The session's name, as tmux reports it on attach.
    var sessionName = "main"
    /// Lines each pane prints after the client attaches, so a test has history to scroll through.
    var scrollbackLines = 0
    /// Whether the app zooms windows of several panes by default, as on a phone, instead of showing them whole.
    var zoomsMultipaneWindows = false
    /// How long the first connection lasts before it drops, as a network drop does; nil keeps it.
    var dropAfter: Duration?
    /// How long the first connection lasts before the stream breaks the control protocol, which ends the session
    /// with "Something went wrong" and no automatic reconnect; nil keeps it. A reconnect comes up as usual.
    var abortAfter: Duration?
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
    /// The windows' height, which the client's size sets when the server follows it.
    var rows = 44
    /// Whether `refresh-client -C WxH` resizes every window to the client's size, as tmux does for its only
    /// client, with a `%layout-change` for each. Off, the windows keep their size whatever the client sends, as
    /// the tests written before the redraw modes expect.
    var followsClientSize = false
    /// The size the client last sent with `refresh-client -C`, as columns and rows; nil until it sends one.
    private(set) var clientSize: (columns: Int, rows: Int)?
    /// How many times the windows changed size for the client, so the transport knows to redraw the panes.
    private(set) var resizes = 0
    /// The width a wider second client holds the windows at once it attaches (`Redraw.wideClientAfter`).
    private var wideClientColumns: Int?
    /// The redraws the panes' programs make (`VOICEMUX_UI_TEST_TMUX_REDRAW`).
    var redraw = Redraw()
    /// Lines the busy pane streamed after its scrollback, by pane, which follow its numbered lines.
    private var streamedLines: [UInt64: Int] = [:]
    /// Panes on their alternate screen, as a full-screen program puts them (`Redraw.alternateAfter`).
    private(set) var alternatePanes: Set<UInt64> = []
    /// The width the windows have when a client reconnects (another client's), until this one's returns.
    var reconnectColumns: Int?
    /// How long each printed line is; longer than `columns`, it wraps.
    var lineWidth: Int?
    /// A path the first pane prints over and over to fill its screen, each copy wrapped across rows
    /// (`VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH`).
    var wrappedPath: String?
    /// Whether the pane's program breaks the path's rows itself, as Ink does: each row full, the rows after
    /// the first indented two columns, and no wrap flag on any. Off, the path is printed whole and the
    /// terminal wraps it.
    var wrapsPathItself = false
    /// With `wrapsPathItself`, the rows it breaks onto start at the left edge, as a capture of tmux's wrapped rows
    /// prints them (`VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF` "bare"), not indented as Ink's are.
    var wrapsPathBare = false
    /// A kitty picture's id whose placeholder cells the first pane prints with no upload before them, as a pane
    /// recaptured after tmux paused it shows (`VOICEMUX_UI_TEST_TMUX_LOST_PICTURE`).
    var lostPictureID: UInt8?
    /// The first connection also sends the picture's upload before its placeholders, as kitty-img does through
    /// tmux's passthrough (`VOICEMUX_UI_TEST_TMUX_PICTURE`, the picture's id): tmux keeps none of it, so a
    /// reconnect's capture brings back only the placeholders.
    var uploadsPicture = false
    /// The upload is `tallPicturePNG`, five times taller than wide, not the square one
    /// (`VOICEMUX_UI_TEST_TMUX_PICTURE_TALL`).
    var uploadsTallPicture = false

    /// The server's pid and session (`$42`, as `greeting` names it).
    static let identity = TmuxServerIdentity(serverPID: 4242, sessionID: 42, sessionCreated: 1_765_000_000)

    /// A 4 by 4 PNG, which `uploadsPicture` sends.
    static let picturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEUlEQVR4nGP477AAjhiI4wAAELEd8eb41x8AAAAASUVORK5CYII="

    /// An 8 by 40 PNG, pink at the top to purple at the bottom, which `uploadsTallPicture` sends.
    static let tallPicturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAoEAIAAAAcUfCpAAAAaklEQVQ4y82UwQ3AIAwDQeqfTMlwfMpIdI/SsEIPyRH8T7Flm+xea2vp97umec8DAK99ECj4glySeU/Qw62XxIEHeQiRRAGWg7x8AXvAF0LKB3PAHg4sX0BwGzmgTcs9zEN/PgTslE+6hwWq95Fo8F9xcQAAAABJRU5ErkJggg=="

    /// The upload of picture `id`, a virtual placement 12 cells by 3, wrapped for tmux's passthrough and written as
    /// tmux writes `%output`: control characters and backslashes in three-digit octal.
    static func pictureUpload(id: UInt8, tall: Bool = false) -> String {
        let png = tall ? tallPicturePNG : picturePNG
        let command = "\u{1b}_Ga=T,U=1,q=2,f=100,i=\(id),c=12,r=3;\(png)\u{1b}\\"
        let wrapped = "\u{1b}Ptmux;" + command.replacingOccurrences(of: "\u{1b}", with: "\u{1b}\u{1b}") + "\u{1b}\\"
        return wrapped.utf8.map { byte in
            byte < 0x20 || byte == UInt8(ascii: "\\")
                ? "\\" + String(repeating: "0", count: 3 - String(byte, radix: 8).count) + String(byte, radix: 8)
                : String(UnicodeScalar(byte))
        }.joined()
    }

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
    /// The server's global user options, by name, which `show-options -g` lists: its `@voicemux-*` tmux config.
    var options: [String: String] = [:]
    /// What runs in each pane, by pane id, for one not at its shell's prompt (`VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS`,
    /// a JSON object such as `{"4":"vim"}`); any other pane runs zsh.
    var paneCommands: [UInt64: String] = [:]

    func paneCommand(of pane: UInt64) -> String {
        paneCommands[pane] ?? "zsh"
    }

    /// Each pane's `@agent_active`, by pane id, for one running a coding agent (`VOICEMUX_UI_TEST_TMUX_AGENT_STATES`,
    /// a JSON object such as `{"1":"2","4":"1"}`: 0 idle, 1 working, 2 needs attention); any other pane has none.
    var paneAgentStates: [UInt64: String] = [:]

    /// A command the first pane's shell runs this long after the client follows `@voicemux-hist`, bumping it as
    /// the plugin's prompt hook does (`VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP`, `<ms>:<command>`).
    var historyBump: (after: Duration, command: String)?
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
    /// `[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]`,
    /// with the options `VOICEMUX_UI_TEST_TMUX_OPTIONS` holds as a JSON object of names and values, for example
    /// `{"@voicemux-theme":"latte"}`. Options alone make a server of one window of one pane.
    init?(environment: [String: String]) {
        let options = environment["VOICEMUX_UI_TEST_TMUX_OPTIONS"].flatMap {
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }
        let windows = environment["VOICEMUX_UI_TEST_TMUX_WINDOWS"].flatMap {
            try? JSONDecoder().decode([Window].self, from: Data($0.utf8))
        } ?? (options == nil ? [] : [Window(id: 0, index: 0, name: "window-0", panes: [0])])
        guard !windows.isEmpty else { return nil }
        self.init(windows: windows)
        self.options = options ?? [:]
        scrollbackLines = environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"].flatMap(Int.init) ?? 0
        zoomsMultipaneWindows = environment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] == "1"
        dropAfter = environment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"].flatMap(Double.init).map { .seconds($0) }
        abortAfter = environment["VOICEMUX_UI_TEST_TMUX_ABORT_AFTER"].flatMap(Double.init).map { .seconds($0) }
        linesPrintedWhileAway = environment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"].flatMap(Int.init) ?? 0
        disturbsAfterReconnect = environment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] == "1"
        historyComesLate = environment["VOICEMUX_UI_TEST_TMUX_LATE_HISTORY"] == "1"
        reconnectColumns = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"].flatMap(Int.init)
        lineWidth = environment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"].flatMap(Int.init)
        wrappedPath = environment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"]
        wrapsPathItself = ["1", "bare"].contains(environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"])
        wrapsPathBare = environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] == "bare"
        lostPictureID = environment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"].flatMap(UInt8.init)
        if let picture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE"].flatMap(UInt8.init) {
            lostPictureID = picture
            uploadsPicture = true
            uploadsTallPicture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_TALL"] == "1"
        }
        if let commands = environment["VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS"].flatMap({
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }) {
            paneCommands = Dictionary(uniqueKeysWithValues: commands.compactMap { key, value in
                UInt64(key).map { ($0, value) }
            })
        }
        if let states = environment["VOICEMUX_UI_TEST_TMUX_AGENT_STATES"].flatMap({
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }) {
            paneAgentStates = Dictionary(uniqueKeysWithValues: states.compactMap { key, value in
                UInt64(key).map { ($0, value) }
            })
        }
        if let bump = environment["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP"], let colon = bump.firstIndex(of: ":"),
           let milliseconds = Int(bump[..<colon]) {
            historyBump = (.milliseconds(milliseconds), String(bump[bump.index(after: colon)...]))
        }
        // The redraw modes measure the app against a server that takes its size, so any list, even an empty
        // one, turns that on.
        if let list = environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] {
            followsClientSize = true
            redraw = Redraw(
                list: list,
                reprintMilliseconds: environment["VOICEMUX_UI_TEST_TMUX_REPRINT_MS"].flatMap(Int.init)
            )
        }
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
        if let wrappedPath, let pane = windows.first?.panes.first {
            return "%output %\(pane) " + wrappedPathOutput(wrappedPath) + "\n"
        }
        if let lostPictureID, let pane = windows.first?.panes.first {
            // Three rows of twelve placeholders in the picture's colour, under a prompt line. With scrollback, that
            // many numbered lines come before it and twelve after, so the picture sits mid-screen with history above.
            let row = "\\033[38;5;\(lostPictureID)m" + String(repeating: "\u{10EEEE}", count: 12) + "\\033[39m\\015\\012"
            let before = scrollbackLines > 0 ? (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() : ""
            let after = scrollbackLines > 0 ? (1...12).map { "after \($0)\\015\\012" }.joined() : ""
            let upload = uploadsPicture ? Self.pictureUpload(id: lostPictureID, tall: uploadsTallPicture) : ""
            return "%output %\(pane) " + before + "$ kitty-img photo.png\\015\\012" + upload + String(repeating: row, count: 3)
                + after + "$ \n"
        }
        guard scrollbackLines > 0 else { return "" }
        return windows.flatMap(\.panes).map { pane in
            "%output %\(pane) " + (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() + "\n"
        }.joined()
    }

    /// `path` again and again down the screen, each copy wrapped across rows at the windows' width: printed
    /// whole for the terminal to wrap, or broken into full rows by the program (`wrapsPathItself`).
    private func wrappedPathOutput(_ path: String) -> String {
        let copy: [String]
        if wrapsPathItself {
            var parts = [String(path.prefix(columns))]
            var rest = path.dropFirst(columns)
            while !rest.isEmpty {
                let indent = wrapsPathBare ? 0 : 2
                parts.append(String(repeating: " ", count: indent) + rest.prefix(columns - indent))
                rest = rest.dropFirst(columns - indent)
            }
            copy = parts
        } else {
            copy = [path]
        }
        let rowsPerCopy = wrapsPathItself ? copy.count : (path.count + columns - 1) / columns
        let copies = max(1, (rows - 1) / max(rowsPerCopy, 1))
        return Array(repeating: copy.map { $0 + "\\015\\012" }.joined(), count: copies).joined()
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
        case "display-message" where command.contains("#{@voicemux-rev}"):
            // The plugin's revision, which never changes: the options are read once, on attach.
            return ("", "1\n")
        case "display-message" where command.contains("#{client_name}"):
            return ("", clientName + "\n")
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
            return ("", windows.flatMap(\.panes).map {
                "%\($0)\t\(paneAgentStates[$0] ?? "")\t\(paneCommand(of: $0))\t\(paneCommand(of: $0))\n"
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

    /// A pane that printed `scrollbackLines` lines, each with CR LF, has the last `rows - 1` on screen above the
    /// empty line the cursor waits on; the rest are its history. `-S -<n> -E -1` reads the last n history lines (`-S -`
    /// all of them), `-a` the alternate screen's saved one (none), `-P` pending output (none), and a plain
    /// capture the screen.
    private func capture(_ words: [String]) -> String {
        guard let pane = target(words, "%") else { return "" }
        let screenRows = rows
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

    /// The pane's printed lines as rows of the windows' width, as tmux wraps them. The first pane of a server with
    /// a lost picture holds that picture's placeholder rows among them, in its colour, as `capture-pane -e` gives
    /// them: tmux keeps the placeholder text but never the upload.
    private func printedRows(of pane: UInt64) -> [String] {
        let wrapped = { (text: String) -> [String] in
            let characters = Array(text)
            return stride(from: 0, to: characters.count, by: self.columns).map {
                String(characters[$0..<min($0 + self.columns, characters.count)])
            }
        }
        let numbered = (1..<lineCount(of: pane) + 1).flatMap { wrapped(line($0, of: pane)) }
        guard let lostPictureID, pane == windows.first?.panes.first else { return numbered }
        let picture = "\u{1b}[38;5;\(lostPictureID)m" + String(repeating: "\u{10EEEE}", count: 12) + "\u{1b}[39m"
        return numbered + ["$ kitty-img photo.png"] + Array(repeating: picture, count: 3)
            + (1...12).flatMap { wrapped("after \($0)") }
    }

    /// Every window to `columns` wide, with the `%layout-change` tmux sends for each.
    mutating func resizeWindows(to columns: Int) -> String {
        self.columns = columns
        return windows.map(layoutChange).joined()
    }

    /// `refresh-client -C WxH` (or tmux 2's `W,H`): the client's new size, which every window takes when the
    /// server follows it, with a `%layout-change` for each. A wider second client keeps the windows at least its
    /// width. A size the windows already have changes nothing, as in tmux.
    private mutating func resizeClient(_ words: [String]) -> String {
        guard let flag = words.firstIndex(of: "-C"), flag + 1 < words.count else { return "" }
        let size = words[flag + 1].split(whereSeparator: { $0 == "x" || $0 == "," }).compactMap { Int($0) }
        guard size.count == 2, size[0] > 0, size[1] > 0 else { return "" }
        clientSize = (size[0], size[1])
        let width = max(size[0], wideClientColumns ?? 0)
        guard followsClientSize, width != columns || size[1] != rows else { return "" }
        columns = width
        rows = size[1]
        resizes += 1
        return windows.map(layoutChange).joined()
    }

    /// `options` as `show-options -g` lists them, each value quoted as tmux quotes one with spaces.
    private var optionLines: String {
        options.sorted { $0.key < $1.key }.map { name, value in
            let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\(name) \"\(escaped)\"\n"
        }.joined()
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
        return "$42 @\(window.id) \(active) %\(activePane(of: window)) \(columns) \(rows) \(layout(of: window)) \(visibleLayout(of: window)) \(window.name)\n"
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
        let body = "\(columns)x\(rows),0,0,\(activePane(of: window))"
        return Self.checksum(body) + "," + body
    }

    /// A pane's state in the client's `list-panes -F` format, at a prompt or, on its alternate screen, in a
    /// full-screen program. The zoomed pane fills its window.
    private func paneRecord(_ pane: UInt64, in window: Window) -> String {
        let fills = window.panes.count == 1 || (isZoomed(window) && activePane(of: window) == pane)
        let widths = columnWidths(window.panes.count)
        let width = fills ? columns : window.panes.firstIndex(of: pane).map { widths[$0] } ?? columns
        let alternate = alternatePanes.contains(pane)
        // After printing its scrollback, the cursor waits on the bottom row and the rest is history. A full-screen
        // program leaves it on its last row too.
        let printed = hasPrinted && scrollbackLines > 0
        let cursorY = printed || alternate ? rows - 1 : 0
        let history = printed ? max(windows.isEmpty ? 0 : printedRows(of: pane).count - (rows - 1), 0) : 0
        return "%\(pane);\(width);\(rows);0;\(cursorY);1;;;;\(alternate ? 1 : 0);4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(history);0;\(rows - 1);8,16;\(paneCommand(of: pane));/home/demo\n"
    }

    /// The widths of `count` panes side by side, less the column tmux draws between each two; the last takes
    /// what's left over.
    private func columnWidths(_ count: Int) -> [Int] {
        guard count > 1 else { return [columns] }
        let each = (columns - (count - 1)) / count
        return Array(repeating: each, count: count - 1) + [columns - (count - 1) - each * (count - 1)]
    }

    /// tmux's layout string for `window`: its one pane, or its panes side by side.
    private func layout(of window: Window) -> String {
        let widths = columnWidths(window.panes.count)
        let body = if window.panes.count > 1 {
            "\(columns)x\(rows),0,0{" + zip(window.panes, widths).enumerated().map { index, pane in
                let x = widths.prefix(index).reduce(0, +) + index
                return "\(pane.1)x\(rows),\(x),0,\(pane.0)"
            }.joined(separator: ",") + "}"
        } else {
            "\(columns)x\(rows),0,0,\(window.panes.first ?? 0)"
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

    /// The bytes `send-keys -H -t %<pane> <hex>...` sends a pane, as the client sends its input; nil for any
    /// other command.
    static func sentInput(in command: String) -> Data? {
        let words = command.split(separator: " ").map(String.init)
        guard words.first == "send-keys", words.contains("-H") else { return nil }
        var bytes = Data()
        var index = 1
        while index < words.count {
            let word = words[index]
            if word == "-t" {
                index += 2
                continue
            }
            if word.hasPrefix("-") {
                index += 1
                continue
            }
            guard word.count == 2, let byte = UInt8(word, radix: 16) else { return nil }
            bytes.append(byte)
            index += 1
        }
        return bytes
    }

    /// The id after `-t` when it has `prefix`: `-t @2` is window 2, `-t %4` pane 4.
    /// A single-quoted tmux word's text.
    private func unquoted(_ word: String) -> String {
        word.count >= 2 && word.hasPrefix("'") && word.hasSuffix("'") ? String(word.dropFirst().dropLast()) : word
    }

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

// MARK: Redraws

extension SimulatedTmuxServer {
    /// The ways the panes' programs redraw, which the redraw-smoothness tests measure the app against. Each comes
    /// from one item of `VOICEMUX_UI_TEST_TMUX_REDRAW`, a comma-separated list such as
    /// `reprint_on_resize,sync_block=3000,spinner_fps=12`; times in seconds count from the client's attach.
    struct Redraw: Sendable, Equatable {
        /// `reprint_on_resize`: every change of the windows' size makes every pane clear its screen and history
        /// and print its lines again, `redrawDelay` later and paced over `reprintPacing`, as Ink does.
        var reprintsOnResize = false
        /// `clear_3j_after=<s>`: the busy pane streams lines, and this long after the attach clears its screen
        /// and history and prints them all again, as Ink does when its output no longer fits.
        var clearAfter: Duration?
        /// `straddle_live=<rows>`: the busy pane keeps a live region of this many rows, erased and drawn again
        /// every `straddleInterval`. Taller than the screen, its erase stops at the screen's top, so the region's
        /// top rows stay in history above the scrollback line and the rest are drawn again below them.
        var straddleRows: Int?
        /// `sync_block=<ms>`: every reprint goes inside one synchronized update (DEC mode 2026) this long, paced
        /// over it instead of `reprintPacing`.
        var syncBlock: Duration?
        /// `spinner_fps=<n>`: the busy pane draws a spinner on its cursor's row this many times a second, a footer
        /// that never goes quiet.
        var spinnerFPS: Int?
        /// `spinner_sync`: each spinner frame goes inside its own synchronized update (DEC mode 2026), as Claude Code
        /// (Ink) draws every frame, including those at the old size while it waits to reprint after a resize.
        var spinnerSync = false
        /// `alternate_after=<s>`: the busy pane switches to its alternate screen and fills it, as a full-screen
        /// program like vim does, and `list-panes` reports it there.
        var alternateAfter: Duration?
        /// `alternate_exit_after=<s>`: the busy pane leaves its alternate screen, as vim does on quitting, and
        /// `list-panes` reports it on the primary screen again.
        var alternateExitAfter: Duration?
        /// `wide_client_after=<s>`: a second client `wideClientColumns` wide attaches and holds every window at
        /// least that wide, as `reconnectColumns` does but without a reconnect.
        var wideClientAfter: Duration?
        /// `VOICEMUX_UI_TEST_TMUX_REPRINT_MS`: how long a reprint takes, from its clear to its last line.
        var reprintPacing: Duration = .milliseconds(1500)
        /// How long after a resize a pane's program redraws, as Ink waits before it reprints.
        var redrawDelay: Duration = .milliseconds(150)
        /// How often a paced reprint sends its next part.
        var reprintFrame: Duration = .milliseconds(50)
        /// How often the busy pane streams a line while `clearAfter` is set.
        var streamInterval: Duration = .milliseconds(100)
        /// How often the straddling live region is erased and drawn again.
        var straddleInterval: Duration = .milliseconds(250)

        init() {}

        /// The redraws `list` names, an item each; items it does not know, or without the value they need, are
        /// left out.
        init(list: String, reprintMilliseconds: Int? = nil) {
            for item in list.split(separator: ",") {
                let parts = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let value = parts.count > 1 ? Double(parts[1]).flatMap { $0 > 0 ? $0 : nil } : nil
                switch parts.first {
                case "reprint_on_resize": reprintsOnResize = true
                case "clear_3j_after": clearAfter = value.map { .seconds($0) }
                case "straddle_live": straddleRows = value.map { Int($0) }
                case "sync_block": syncBlock = value.map { .milliseconds($0) }
                case "spinner_fps": spinnerFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
                case "spinner_sync": spinnerSync = true
                case "alternate_after": alternateAfter = value.map { .seconds($0) }
                case "alternate_exit_after": alternateExitAfter = value.map { .seconds($0) }
                case "wide_client_after": wideClientAfter = value.map { .seconds($0) }
                default: break
                }
            }
            if let reprintMilliseconds, reprintMilliseconds > 0 { reprintPacing = .milliseconds(reprintMilliseconds) }
        }
    }

    /// The width of the wider second client (`Redraw.wideClientAfter`).
    static let wideClientColumns = 120

    /// Erase the screen, erase the history (`ESC[3J`) and home the cursor: Ink's full clear before a reprint.
    static let fullClear = "\\033[2J\\033[3J\\033[H"
    /// The start and end of a synchronized update (DEC private mode 2026).
    static let beginSynchronizedUpdate = "\\033[?2026h"
    static let endSynchronizedUpdate = "\\033[?2026l"
    /// Switch to the alternate screen, saving the cursor, as vim does on start.
    static let enterAlternateScreen = "\\033[?1049h"
    /// Switch back to the primary screen, restoring the cursor, as vim does on quitting.
    static let leaveAlternateScreen = "\\033[?1049l"
    /// The frames of the busy pane's spinner.
    static let spinnerFrames = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")

    /// The pane the redraws happen in: the active pane of the window on screen.
    var busyPane: UInt64 {
        windows.first { $0.id == activeWindow }.map { activePane(of: $0) } ?? windows.first?.panes.first ?? 0
    }

    /// How many numbered lines `pane` has printed: its scrollback and any it streamed after.
    func lineCount(of pane: UInt64) -> Int {
        scrollbackLines + streamedLines[pane, default: 0]
    }

    /// What the panes send after the windows change size, each after the delay before it: `Redraw.redrawDelay` later,
    /// a pane on its alternate screen fills it again at the new size, and with `reprintsOnResize` every other
    /// pane reprints.
    func redrawAfterResize() -> [(Duration, String)] {
        let panes = windows.flatMap(\.panes)
        let full = panes.filter(alternatePanes.contains).map { "%output %\($0) " + alternateScreen(of: $0) + "\n" }
        var redraws = reprint(of: redraw.reprintsOnResize ? panes.filter { !alternatePanes.contains($0) } : [])
        guard !full.isEmpty || !redraws.isEmpty else { return [] }
        if redraws.isEmpty { redraws = [(.zero, "")] }
        redraws[0] = (redraw.redrawDelay, full.joined() + redraws[0].1)
        return redraws
    }

    /// `panes` clearing their screens and history and printing all their lines again, paced over
    /// `reprintPacing` (or the `syncBlock`, which the reprint then starts and ends), each part after the delay
    /// before it. The first part goes at once; every pane ends as it was, with its cursor below its last line.
    func reprint(of panes: [UInt64]) -> [(Duration, String)] {
        guard !panes.isEmpty else { return [] }
        let span = redraw.syncBlock ?? redraw.reprintPacing
        let parts = max(1, Int(span / redraw.reprintFrame))
        let interval = span / parts
        let pieces = panes.map { pane in
            [Self.fullClear] + (1..<lineCount(of: pane) + 1).map { line($0, of: pane) + "\\015\\012" }
        }
        var reprint: [(Duration, String)] = (0..<parts).map { part in
            let text = zip(panes, pieces).map { pane, pieces in
                var data = pieces[part * pieces.count / parts..<(part + 1) * pieces.count / parts].joined()
                if part == 0, redraw.syncBlock != nil { data = Self.beginSynchronizedUpdate + data }
                return data.isEmpty ? "" : "%output %\(pane) \(data)\n"
            }.joined()
            return (part == 0 ? .zero : interval, text)
        }
        if redraw.syncBlock != nil {
            // The block ends a whole span after it starts.
            reprint.append((interval, panes.map { "%output %\($0) \(Self.endSynchronizedUpdate)\n" }.joined()))
        }
        return reprint
    }

    /// The busy pane prints one more numbered line, first erasing its cursor's row, where a spinner may be.
    mutating func streamLine() -> String {
        let pane = busyPane
        streamedLines[pane, default: 0] += 1
        return "%output %\(pane) \\015\\033[2K" + line(lineCount(of: pane), of: pane) + "\\015\\012\n"
    }

    /// The busy pane's spinner at its `tick`th frame, drawn over its cursor's row without moving down.
    func spinnerFrame(_ tick: Int) -> String {
        let frame = Self.spinnerFrames[tick % Self.spinnerFrames.count]
        let text = "\\015\\033[2K\(frame) Working \(tick)"
        guard redraw.spinnerSync else { return "%output %\(busyPane) \(text)\n" }
        return "%output %\(busyPane) \(Self.beginSynchronizedUpdate)\(text)\(Self.endSynchronizedUpdate)\n"
    }

    /// The busy pane's straddling live region at its `number`th frame: from the second on, up `straddleRows - 1`
    /// rows erasing each (the terminal stops at the screen's top), then every row of the region again, the cursor
    /// left at the end of its last row.
    func straddleFrame(_ number: Int) -> String {
        guard let regionRows = redraw.straddleRows, regionRows > 0 else { return "" }
        let pane = busyPane
        let erase = number == 0 ? "" : String(repeating: "\\033[2K\\033[1A", count: regionRows - 1) + "\\033[2K\\033[G"
        let region = (1...regionRows).map { "pane \(pane) live \(number) row \($0)" }.joined(separator: "\\015\\012")
        return "%output %\(pane) " + erase + region + "\n"
    }

    /// The busy pane goes to its alternate screen and fills it, as vim does on start; `list-panes` reports it
    /// there from now on.
    mutating func enterAlternateScreen() -> String {
        let pane = busyPane
        alternatePanes.insert(pane)
        return "%output %\(pane) " + Self.enterAlternateScreen + alternateScreen(of: pane) + "\n"
    }

    /// The busy pane leaves its alternate screen, as vim does on quitting: the terminal shows the primary screen
    /// it kept, with the cursor back on its row, and the shell redraws its prompt's row there. `list-panes` reports
    /// it on the primary screen from now on. Nothing when the pane isn't on its alternate screen.
    mutating func leaveAlternateScreen() -> String {
        let pane = busyPane
        guard alternatePanes.remove(pane) != nil else { return "" }
        return "%output %\(pane) " + Self.leaveAlternateScreen + "\\015\\033[2K\n"
    }

    /// A full-screen program's screen at the windows' size: cleared, then each row placed and written, cut to the
    /// width so no row wraps and the screen never scrolls.
    func alternateScreen(of pane: UInt64) -> String {
        "\\033[H\\033[2J" + (1...max(rows, 1)).map { row in
            "\\033[\(row);1H" + String("pane \(pane) alternate row \(row)".prefix(columns))
        }.joined()
    }

    /// A second client `wideClientColumns` wide attaches: every window widens to it, with a `%layout-change`
    /// each, and stays at least that wide whatever this client sends.
    mutating func attachWideClient() -> String {
        wideClientColumns = Self.wideClientColumns
        guard columns < Self.wideClientColumns else { return "" }
        resizes += 1
        return resizeWindows(to: Self.wideClientColumns)
    }
}
#endif
