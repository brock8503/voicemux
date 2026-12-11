#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// A tmux server for UI tests that answers what the client asks, so windows and panes can come and go:
/// `new-window`, `select-window`, `select-pane`, `resize-pane` (its zoom), `kill-pane`, `kill-window`,
/// `join-pane` and `rename-window` change its windows and send the notifications tmux would; `select-pane -T` titles a
/// pane. Every other command succeeds with no output.
///
/// `DeterministicTmuxControlTransport` replays one fixed attach and answers nothing after it; this one is for
/// tests that need the topology to change.
actor SimulatedTmuxControlTransport: TmuxControlTransport {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    let continuation: AsyncThrowingStream<Data, Error>.Continuation
    var server: SimulatedTmuxServer
    private var started = false
    /// The connection has ended, so the redraws that repeat stop.
    var finished = false
    /// The panes have printed what they print on attach, so a redraw has something to reprint.
    var panesHavePrinted = false
    /// Panes in the middle of a paced reprint, which the busy pane's streaming waits for.
    var reprinting: Set<UInt64> = []
    /// Counts the windows' size changes; a reprint stops when a newer one starts its own.
    var resizeGeneration = 0
    /// The width each pane's ruler program draws its rows at next, once it has drawn them first (`Redraw.rulerDelay`).
    var rulerTargets: [UInt64: Int]?
    /// The width each pane on its alternate screen last had: its full-screen program repaints when tmux changes it
    /// (`repaintAlternateScreensForNewWidths`).
    var alternateWidths: [UInt64: Int] = [:]
    /// The first pane's shell has been set to run a command and bump `@voicemux-hist` (`historyBump`).
    private var historyBumpScheduled = false
    /// The link's state (`SimulatedTmuxServer.network`): what is on its way, each with when it arrives, and when the
    /// last of it does, which nothing after it may beat.
    var network: SimulatedNetwork?
    var inFlight: [(arrives: ContinuousClock.Instant, text: String)] = []
    var lastArrival: ContinuousClock.Instant?
    var deliveryScheduled = false
    /// Panes tmux paused (`Redraw.pauseEvery`), whose output goes nowhere until the client recaptures them.
    var pausedPanes: Set<UInt64> = []
    /// The lost picture's pane has been captured once, which starts the race (`racesPictureRestore`).
    private var pictureRaceStarted = false
    /// With `Redraw.recaptureDelay`, the lines sent so far, answered one after another, so a held capture holds the
    /// replies after it as tmux's command queue does; `answeringLine` counts them, for the last to clear it.
    private var answering: Task<Void, Never>?
    private var answeringLine = 0
    /// Each client pause's number, so its safety limit (`clientPauseLimit`) ends only that pause.
    var clientPauseNumbers: [UInt64: Int] = [:]
    var clientPauseCount = 0

    init(server: SimulatedTmuxServer) {
        self.server = server
        network = server.network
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
        if connection.number > 1, let wide = server.reconnectColumns {
            // Another client owns the window's size when this one comes back, so it attaches at that width. The
            // size this client sends is held a moment, then taken, as tmux does once this client is the latest.
            server.columns = wide
            server.clientSizeHold = .whole
            Task {
                try? await Task.sleep(for: self.server.reconnectSizeReturn)
                self.takeClientSize()
            }
        }
        continuation.yield(Data(server.greeting.utf8))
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
        if connection.number == 1, let late = server.lateSession {
            Task {
                try? await Task.sleep(for: late.after)
                guard !self.finished else { return }
                SimulatedSessionChanges.shared.make(late.name)
                // As tmux 3.8 tells a control client of a session made elsewhere: its new window, unlinked from this
                // client's session, then that the sessions changed.
                self.yield("%unlinked-window-add @\(Self.lateSessionWindowID)\n%sessions-changed\n")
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
        if let late = server.lateClientSize {
            Task {
                try? await Task.sleep(for: late)
                guard !self.finished else { return }
                self.takeClientSize()
            }
        }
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
    /// The late session's window, numbered past any a test describes.
    private static let lateSessionWindowID = 900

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

    func send(_ data: Data) async throws {
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let delay = server.redraw.recaptureDelay else {
                answer(line)
                if finished { return }
                continue
            }
            let previous = answering
            answeringLine += 1
            let number = answeringLine
            answering = Task {
                await previous?.value
                await self.answerInTurn(line, recaptureDelay: delay, number: number)
            }
        }
    }

    /// `line` answered once every line before it is (`answering`), and `delay` later when it captures a pane the
    /// client has paused.
    private func answerInTurn(_ line: Substring, recaptureDelay delay: Duration, number: Int) async {
        defer { if number == answeringLine { answering = nil } }
        guard !finished else { return }
        let targets = Set(line.components(separatedBy: "-t %").dropFirst().compactMap { UInt64($0.prefix { $0.isNumber }) })
        if line.contains("capture-pane"), !targets.isDisjoint(with: server.clientPausedPanes) {
            try? await Task.sleep(for: delay)
            guard !finished else { return }
        }
        answer(line)
    }

    /// One line of commands from the client: its replies, any echo of input it sends, and what follows them.
    private func answer(_ line: Substring) {
        if line == TmuxControlClientExit.command {
            finished = true
            continuation.finish()
            return
        }
        var echoes = ""
        for command in line.components(separatedBy: " ; ") {
            guard let input = SimulatedTmuxServer.sentInput(in: command) else { continue }
            Task { @MainActor in SimulatedTmuxInputProbe.shared.append(input) }
            echoes += server.echo(of: input, in: command)
        }
        let resizes = server.resizes
        let paused = server.clientPausedPanes
        let reply = server.answer(String(line))
        if network == nil { continuation.yield(Data(reply.utf8)) } else { yield(reply) }
        if server.racesPictureRestore, !pictureRaceStarted, line.contains("capture-pane"),
           let pane = server.windows.first?.panes.first, line.contains("-t %\(pane)") {
            pictureRaceStarted = true
            startPictureRace(pane: pane)
        }
        yield(echoes)
        // A recapture, or the client asking tmux to go on, ends a pause.
        if !pausedPanes.isEmpty, line.contains("capture-pane") || line.contains("continue") {
            pausedPanes = pausedPanes.filter { !line.contains("%\($0)") }
        }
        if server.resizes != resizes { redrawAfterResize() }
        redrawRulersForNewWidths()
        repaintAlternateScreensForNewWidths()
        if line.contains("refresh-client -B '\(TmuxShellHistoryMonitor.subscriptionName):") { scheduleHistoryBump() }
        limitClientPauses(from: paused)
    }

    /// One server and session for every connection, as a reconnect to the same tmux finds; none for a session the
    /// launch script creates, which doesn't exist yet when it prints (`SimulatedTmuxServer.printsIdentityAtStartup`).
    func serverIdentity() async -> TmuxServerIdentity? {
        server.printsIdentityAtStartup ? SimulatedTmuxServer.identity : nil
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

/// The windows and panes of one tmux session, and what tmux answers each control-mode command with.
/// Windows start 83x44; a window has one pane, or two side by side, and a window of two can be zoomed on one.
/// A server that follows the client's size (`followsClientSize`) takes the size each `refresh-client -C` sends.
struct SimulatedTmuxServer: Sendable {
    struct Window: Sendable, Decodable {
        var id: UInt64
        var index: Int
        var name: String
        var panes: [UInt64]
        /// Zoomed on its active pane, which then fills the window. Windows start unzoomed, the client zooming them,
        /// unless the launch's windows say `"zoomed":true`, as tmux keeps a zoom an earlier client made.
        var zoomed = false

        init(id: UInt64, index: Int, name: String, panes: [UInt64], zoomed: Bool = false) {
            self.id = id
            self.index = index
            self.name = name
            self.panes = panes
            self.zoomed = zoomed
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try container.decode(UInt64.self, forKey: .id),
                index: try container.decode(Int.self, forKey: .index),
                name: try container.decode(String.self, forKey: .name),
                panes: try container.decode([UInt64].self, forKey: .panes),
                zoomed: try container.decodeIfPresent(Bool.self, forKey: .zoomed) ?? false
            )
        }

        private enum CodingKeys: String, CodingKey {
            case id, index, name, panes, zoomed
        }
    }

    var windows: [Window]
    /// This client's name, as `#{client_name}` gives it: a control client's tty.
    var clientName = "/dev/pts/0"
    /// The other clients attached to the session, which Detach Others detaches; `VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS`
    /// gives how many.
    var otherClientNames: [String] = []
    /// The server's environment and server options, shared by every client given the same store.
    var store = SimulatedTmuxServerStore()
    /// The session's name, as tmux reports it on attach.
    var sessionName = "main"
    /// Whether the launch script prints the server's identity before tmux starts, as it does for a session that
    /// exists; off for one it creates. Either way the identity query (`TmuxServerIdentity.queryCommand`) answers.
    var printsIdentityAtStartup = true
    /// Whether the identity query names the server, or prints the empty fields of a tmux without the formats.
    var answersIdentityQuery = true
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
    /// A session another client makes this long after the first attach (`VOICEMUX_UI_TEST_TMUX_LATE_SESSION`, its
    /// name, and `VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER`, in seconds): tmux tells every client its sessions changed.
    var lateSession: (name: String, after: Duration)?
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
    /// client, with a `%layout-change` for each. Off, the windows keep their size whatever the client sends. A
    /// server made from the launch environment follows it unless `VOICEMUX_UI_TEST_TMUX_FIXED_SIZE` is `1`.
    var followsClientSize = false
    /// The size the client last sent with `refresh-client -C`, as columns and rows; nil until it sends one.
    var clientSize: (columns: Int, rows: Int)?
    /// How many times the windows changed size for the client, so the transport knows to redraw the panes.
    var resizes = 0
    /// The width a wider second client holds the windows at once it attaches (`Redraw.wideClientAfter`).
    var wideClientColumns: Int?
    /// The redraws the panes' programs make (`VOICEMUX_UI_TEST_TMUX_REDRAW`).
    var redraw = Redraw()
    /// Panes the client paused for a recapture (`refresh-client -A '%<pane>:pause'`), until it continues them: tmux
    /// sends none of their output meanwhile.
    var clientPausedPanes: Set<UInt64> = []
    /// Lines the busy pane streamed after its scrollback, by pane, which follow its numbered lines.
    var streamedLines: [UInt64: Int] = [:]
    /// Panes on their alternate screen, as a full-screen program puts them (`Redraw.alternateAfter`).
    var alternatePanes: Set<UInt64> = []
    /// The width the windows have when a client reconnects (another client's), until this one's returns.
    var reconnectColumns: Int?
    /// How long after a reconnect at `reconnectColumns` the windows take this client's size
    /// (`VOICEMUX_UI_TEST_TMUX_RECONNECT_RETURN_MS`).
    var reconnectSizeReturn: Duration = .milliseconds(600)
    /// How long each printed line is; longer than `columns`, it wraps.
    var lineWidth: Int?
    /// What each line run to `lineWidth` ends with, so a test can find its last columns
    /// (`VOICEMUX_UI_TEST_TMUX_LINE_END`).
    var lineEnd = ""
    /// Whether a pane prints back what it is sent, as a shell's line editor does, so typing moves its cursor
    /// (`VOICEMUX_UI_TEST_TMUX_ECHO` is `1`).
    var echoesInput = false
    /// How much of its current long line the busy pane has printed (`Redraw.longLineRate`).
    var longLinePrinted = 0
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
    /// Another program's frame lands inside the picture's upload, as Claude Code's do when it draws while
    /// `kitty-img` uploads (`VOICEMUX_UI_TEST_TMUX_PICTURE_INTERLEAVED`): its sequences come with a single ESC, and
    /// its title and link end in `ESC \`, which reads as the passthrough's end.
    var interleavesPictureFrame = false
    /// The windows keep their size until the copy of the lost picture waits to go in, and take the client's in the
    /// same read as what it waits for (`VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE`).
    var racesPictureRestore = false
    /// What of the client's size the windows don't take yet, as tmux keeps a window's size until something gives it
    /// the client's (`takeClientSize`); nil, they take it as it comes.
    var clientSizeHold: ClientSizeHold?
    enum ClientSizeHold { case whole, rows }
    /// How long after the attach the windows take the client's size (`VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE`, in
    /// seconds): until then they keep their own, or with `VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY=1` only their
    /// height, so a pane hydrates at a size other than the client's and changes it late.
    var lateClientSize: Duration?

    /// The server's pid and session (`$42`, as `greeting` names it).
    static let identity = TmuxServerIdentity(serverPID: 4242, sessionID: 42, sessionCreated: 1_765_000_000)
    /// The window of a session `new-session -d` makes, which this client is told of only as unlinked.
    static let madeSessionWindowID = 901

    /// The link between the server and the client (`VOICEMUX_UI_TEST_TMUX_NETWORK`); nil delivers at once.
    var network: SimulatedNetwork?
    /// A recorded program's output the busy pane plays, each part at its time from the start, over and over
    /// (`VOICEMUX_UI_TEST_TMUX_REPLAY`, a sanitized fixture's path: JSON lines of `{"t": <ms>, "d": <%output data>}`).
    var replay: [(at: Duration, data: String)] = []
    /// Each pane's live region (`Redraw.inkRows`), its rows as last drawn, below its numbered lines.
    var liveRegions: [UInt64: [String]] = [:]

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
    /// The width each pane's ruler program last drew its rows at (`Redraw.rulerDelay`); nil until they first draw. A
    /// capture of a pane reads its rows at that width, as tmux keeps them.
    var rulerWidths: [UInt64: Int]?
    /// What runs in each pane, by pane id, for one not at its shell's prompt (`VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS`,
    /// a JSON object such as `{"4":"vim"}`); any other pane runs the program its redraws model (`Redraw.program`),
    /// else zsh.
    var paneCommands: [UInt64: String] = [:]

    func paneCommand(of pane: UInt64) -> String {
        paneCommands[pane] ?? redraw.program ?? "zsh"
    }

    /// Each pane's `@agent_active`, by pane id, for one running a coding agent (`VOICEMUX_UI_TEST_TMUX_AGENT_STATES`,
    /// a JSON object such as `{"1":"2","4":"1"}`: 0 idle, 1 working, 2 needs attention); any other pane has none.
    var paneAgentStates: [UInt64: String] = [:]
    /// Titles `select-pane -T` gave panes; any other pane's title is its program.
    var paneTitles: [UInt64: String] = [:]
    /// The key bindings: tmux's default prefix and prefix table, or with `VOICEMUX_UI_TEST_TMUX_KEYS=custom` a
    /// config that moves the prefix to Ctrl+A and binds a few keys of its own (`customKeys`).
    var keys = SimulatedTmuxKeys.defaults

    /// A command the first pane's shell runs this long after the client follows `@voicemux-hist`, bumping it as
    /// the plugin's prompt hook does (`VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP`, `<ms>:<command>`).
    var historyBump: (after: Duration, command: String)?
    /// The window on screen, by id.
    var activeWindow: UInt64
    var activePanes: [UInt64: UInt64] = [:]
    /// How far `resize-pane -L/-R` moved each window's first border, in cells, by window id; left is negative.
    var borderShifts: [UInt64: Int] = [:]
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
        let otherClients = environment["VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS"].flatMap(Int.init) ?? 0
        otherClientNames = (0..<max(0, otherClients)).map { "/dev/pts/\($0 + 1)" }
        // As tmux does for its only client; `VOICEMUX_UI_TEST_TMUX_FIXED_SIZE=1` holds the windows at their own
        // size whatever the client sends, as another client would.
        followsClientSize = environment["VOICEMUX_UI_TEST_TMUX_FIXED_SIZE"] != "1"
        dropAfter = environment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"].flatMap(Double.init).map { .seconds($0) }
        abortAfter = environment["VOICEMUX_UI_TEST_TMUX_ABORT_AFTER"].flatMap(Double.init).map { .seconds($0) }
        linesPrintedWhileAway = environment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"].flatMap(Int.init) ?? 0
        if let name = environment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION"], !name.isEmpty {
            let after = environment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER"].flatMap(Double.init) ?? 3
            lateSession = (name, .seconds(after))
        }
        disturbsAfterReconnect = environment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] == "1"
        historyComesLate = environment["VOICEMUX_UI_TEST_TMUX_LATE_HISTORY"] == "1"
        reconnectColumns = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"].flatMap(Int.init)
        if let returnAfter = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_RETURN_MS"].flatMap(Int.init) {
            reconnectSizeReturn = .milliseconds(returnAfter)
        }
        lineWidth = environment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"].flatMap(Int.init)
        if environment["VOICEMUX_UI_TEST_TMUX_KEYS"] == "custom" { keys = .custom }
        lineEnd = environment["VOICEMUX_UI_TEST_TMUX_LINE_END"] ?? ""
        echoesInput = environment["VOICEMUX_UI_TEST_TMUX_ECHO"] == "1"
        wrappedPath = environment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"]
        wrapsPathItself = ["1", "bare"].contains(environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"])
        wrapsPathBare = environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] == "bare"
        lostPictureID = environment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"].flatMap(UInt8.init)
        racesPictureRestore = environment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE"] == "1"
        lateClientSize = environment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE"].flatMap(Double.init).map { .seconds($0) }
        if racesPictureRestore || lateClientSize != nil {
            clientSizeHold = environment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY"] == "1" ? .rows : .whole
        }
        if let picture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE"].flatMap(UInt8.init) {
            lostPictureID = picture
            uploadsPicture = true
            uploadsTallPicture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_TALL"] == "1"
            interleavesPictureFrame = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_INTERLEAVED"] == "1"
        }
        network = environment["VOICEMUX_UI_TEST_TMUX_NETWORK"].flatMap(SimulatedNetwork.init(list:))
        replay = environment["VOICEMUX_UI_TEST_TMUX_REPLAY"].map(Self.replayParts(atPath:)) ?? []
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
        if let list = environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] {
            redraw = Redraw(
                list: list,
                reprintMilliseconds: environment["VOICEMUX_UI_TEST_TMUX_REPRINT_MS"].flatMap(Int.init)
            )
        }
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
}
#endif
