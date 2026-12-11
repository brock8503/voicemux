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
    /// The width each pane's ruler program draws its rows at next, once it has drawn them first (`Redraw.rulerDelay`).
    private var rulerTargets: [UInt64: Int]?
    /// The width each pane on its alternate screen last had: its full-screen program repaints when tmux changes it
    /// (`repaintAlternateScreensForNewWidths`).
    private var alternateWidths: [UInt64: Int] = [:]
    /// The first pane's shell has been set to run a command and bump `@voicemux-hist` (`historyBump`).
    private var historyBumpScheduled = false
    /// The link's state (`SimulatedTmuxServer.network`): what is on its way, each with when it arrives, and when the
    /// last of it does, which nothing after it may beat.
    private var network: SimulatedNetwork?
    private var inFlight: [(arrives: ContinuousClock.Instant, text: String)] = []
    private var lastArrival: ContinuousClock.Instant?
    private var deliveryScheduled = false
    /// Panes tmux paused (`Redraw.pauseEvery`), whose output goes nowhere until the client recaptures them.
    private var pausedPanes: Set<UInt64> = []
    /// The lost picture's pane has been captured once, which starts the race (`racesPictureRestore`).
    private var pictureRaceStarted = false
    /// With `Redraw.recaptureDelay`, the lines sent so far, answered one after another, so a held capture holds the
    /// replies after it as tmux's command queue does; `answeringLine` counts them, for the last to clear it.
    private var answering: Task<Void, Never>?
    private var answeringLine = 0
    /// Each client pause's number, so its safety limit (`clientPauseLimit`) ends only that pause.
    private var clientPauseNumbers: [UInt64: Int] = [:]
    private var clientPauseCount = 0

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

    // MARK: Redraws

    /// The one-off redraws `SimulatedTmuxServer.Redraw` times from the attach: the busy pane's full clear, its
    /// switch to the alternate screen, and the wider second client.
    private func scheduleTimedRedraws() {
        let redraw = server.redraw
        if redraw.widthRedrawDelay != nil {
            Task {
                // Once the client has a terminal for each pane, as the scrollback's output waits for.
                try? await Task.sleep(for: .seconds(2))
                guard !self.finished else { return }
                let widths = self.server.paneWidths
                self.server.rulerWidths = widths
                self.rulerTargets = widths
                let screens = widths.sorted { $0.key < $1.key }.map { pane, width in
                    self.server.rulerScreen(of: pane, width: width)
                }
                self.yield(screens.joined())
            }
        }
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
        if redraw.inkRows != nil { repeatEvery(.seconds(1) / redraw.inkFPS, .ink) }
        if redraw.altProgram != nil { repeatEvery(.seconds(1) / redraw.altFPS, .alternate) }
        if redraw.appendRate != nil { repeatEvery(redraw.appendInterval, .append) }
        if redraw.longLineRate != nil { repeatEvery(redraw.appendInterval, .longLine) }
        if let every = redraw.regionClearEvery { repeatEvery(every, .regionClear, skippingFirst: true) }
        if let every = redraw.pauseEvery { repeatEvery(every, .pause, skippingFirst: true) }
        if !server.replay.isEmpty { playReplay() }
    }

    /// Plays the recorded output (`SimulatedTmuxServer.replay`) into the busy pane with its timing, from the start
    /// again once it ends, until the connection does.
    private func playReplay() {
        let parts = server.replay
        Task {
            while !self.finished {
                let start = ContinuousClock.now
                for part in parts {
                    try? await Task.sleep(until: start + part.at, clock: .continuous)
                    guard !self.finished else { return }
                    self.yieldUnlessPaused("%output %\(self.server.busyPane) \(part.data)\n")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A redraw that repeats.
    private enum LiveRedraw {
        case stream, spinner, straddle, ink, alternate, append, longLine, regionClear, pause
    }

    /// Sends `redraw`'s next frame every `interval` until the connection ends. The streamed lines and the
    /// spinner wait while the busy pane reprints, as its program would.
    private func repeatEvery(_ interval: Duration, _ redraw: LiveRedraw, skippingFirst: Bool = false) {
        Task {
            var tick = 0
            if skippingFirst { try? await Task.sleep(for: interval) }
            while !self.finished {
                let waits = self.reprinting.contains(self.server.busyPane)
                switch redraw {
                case .stream where !waits: self.yield(self.server.streamLine())
                case .spinner where !waits: self.yield(self.server.spinnerFrame(tick))
                case .straddle: self.yield(self.server.straddleFrame(tick))
                case .ink where !waits: self.yieldUnlessPaused(self.server.inkFrame(tick))
                case .alternate where !waits: self.yieldUnlessPaused(self.server.alternateFrame(tick))
                case .append where !waits: self.yieldUnlessPaused(self.server.appendPart(tick))
                case .longLine where !waits: self.yieldUnlessPaused(self.server.longLinePart(tick))
                case .regionClear where !waits: self.yieldUnlessPaused(self.server.regionClear())
                case .pause: self.pauseBusyPane()
                default: break
                }
                tick += 1
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// The windows take the size the client last sent, held until now, and the panes redraw for it.
    private func takeClientSize() {
        let resizes = server.resizes
        yield(server.takeClientSize())
        if server.resizes != resizes { redrawAfterResize() }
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

    /// Each pane tmux gave a new width draws its rulers (or Ink's box) again at it, `Redraw.widthRedrawDelay` later, as
    /// a TUI does once it has the size; a pane whose width changes again first draws only at the last.
    private func redrawRulersForNewWidths() {
        guard let delay = server.redraw.widthRedrawDelay, var targets = rulerTargets else { return }
        for (pane, width) in server.paneWidths where targets[pane] != width {
            targets[pane] = width
            Task {
                try? await Task.sleep(for: delay)
                guard !self.finished, self.server.paneWidths[pane] == width else { return }
                self.server.rulerWidths?[pane] = width
                self.yield(self.server.rulerScreen(of: pane, width: width))
            }
        }
        rulerTargets = targets
    }

    /// Each pane on its alternate screen that tmux gave a new width repaints its whole screen at it, `Redraw.redrawDelay`
    /// later, as a full-screen program does on SIGWINCH (a zoomed window's pane a switch widens, say); a pane whose
    /// width changes again first repaints only at the last.
    private func repaintAlternateScreensForNewWidths() {
        let widths = server.paneWidths
        for pane in server.alternatePanes {
            guard let width = widths[pane] else { continue }
            defer { alternateWidths[pane] = width }
            guard let previous = alternateWidths[pane], previous != width else { continue }
            Task {
                try? await Task.sleep(for: self.server.redraw.redrawDelay)
                let parts = self.server.alternateScreenParts(of: pane, width: width)
                // The program draws nothing else until its repaint is out, however the link splits it.
                self.reprinting.insert(pane)
                defer { self.reprinting.remove(pane) }
                for (index, part) in parts.enumerated() {
                    if index > 0, let gap = self.server.redraw.altChunks?.gap { try? await Task.sleep(for: gap) }
                    guard !self.finished, self.server.paneWidths[pane] == width,
                          self.server.alternatePanes.contains(pane)
                    else { return }
                    self.yield("%output %\(pane) " + part + "\n")
                }
            }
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

    /// Sends `text` over the link: at once without a `network`, else after its delay, never before what was sent
    /// before it, and with whatever else has arrived by then in one read.
    private func yield(_ text: String) {
        let text = server.clientPausedPanes.isEmpty ? text : droppingClientPausedOutput(text)
        guard !text.isEmpty else { return }
        guard var link = network else {
            continuation.yield(Data(text.utf8))
            return
        }
        let now = ContinuousClock.now
        let arrives: ContinuousClock.Instant
        if let last = lastArrival, last > now, link.joinsBurst() {
            arrives = last
        } else {
            arrives = max(lastArrival ?? now, now + link.delay())
        }
        network = link
        lastArrival = arrives
        inFlight.append((arrives, text))
        scheduleDelivery()
    }

    private func scheduleDelivery() {
        guard !deliveryScheduled, let first = inFlight.first else { return }
        deliveryScheduled = true
        Task {
            try? await Task.sleep(until: first.arrives, clock: .continuous)
            self.deliver()
        }
    }

    /// Everything that has arrived, in one read.
    private func deliver() {
        deliveryScheduled = false
        let now = ContinuousClock.now
        let arrived = inFlight.prefix { $0.arrives <= now }
        inFlight.removeFirst(arrived.count)
        if !arrived.isEmpty { continuation.yield(Data(arrived.map(\.text).joined().utf8)) }
        scheduleDelivery()
    }

    /// The busy pane's output, unless tmux has paused it: then it goes nowhere, as tmux drops it, and the client's
    /// recapture finds what it printed.
    private func yieldUnlessPaused(_ text: String) {
        guard !pausedPanes.contains(server.busyPane) else { return }
        yield(text)
    }

    /// tmux pauses the busy pane (`Redraw.pauseEvery`) until the client recaptures it, or for at most
    /// `pauseLimit`.
    private func pauseBusyPane() {
        let pane = server.busyPane
        guard pausedPanes.insert(pane).inserted else { return }
        yield("%pause %\(pane)\n")
        Task {
            try? await Task.sleep(for: Self.pauseLimit)
            self.pausedPanes.remove(pane)
        }
    }

    /// The longest a pause lasts without a recapture.
    static let pauseLimit: Duration = .seconds(2)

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

    /// Ends each pause the client began since `before` `clientPauseLimit` later, should its continue not have come.
    private func limitClientPauses(from before: Set<UInt64>) {
        for pane in server.clientPausedPanes.subtracting(before) {
            clientPauseCount += 1
            let number = clientPauseCount
            clientPauseNumbers[pane] = number
            Task {
                try? await Task.sleep(for: Self.clientPauseLimit)
                guard self.clientPauseNumbers[pane] == number else { return }
                self.server.clientPausedPanes.remove(pane)
            }
        }
    }

    /// The longest a client's pause lasts without its continue: tmux keeps it, but a test shouldn't lose a pane to a
    /// continue that never came.
    static let clientPauseLimit: Duration = .seconds(5)

    /// `text` without the `%output` lines of the panes the client has paused, which tmux drops.
    private func droppingClientPausedOutput(_ text: String) -> String {
        let paused = server.clientPausedPanes.map { "%output %\($0) " }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in !paused.contains { line.hasPrefix($0) } }
            .joined(separator: "\n")
    }

    /// As the phone's log showed: the pane hydrated at the window's old size, and the app asked to put the
    /// picture's copy back while it couldn't go in yet (there, other panes' captures were still arriving). What it
    /// waited for ended in the same read as tmux giving the window the client's size, so the copy went in as the
    /// client began to recapture the pane, which drops the pane's output. Here the windows keep their size until
    /// then, the pane's program starts another upload once the pane is captured, which the copy waits for, and its
    /// last chunk comes five seconds later with the client's size.
    private func startPictureRace(pane: UInt64) {
        let (first, last) = SimulatedTmuxServer.pictureUploadInTwo(id: 99)
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !self.finished else { return }
            self.yield("%output %\(pane) \(first)\n")
            try? await Task.sleep(for: .seconds(5))
            guard !self.finished else { return }
            self.yield("%output %\(pane) \(last)\n" + self.server.takeClientSize())
        }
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

/// The sessions made and killed on the simulated server after the attach (`SimulatedTmuxServer.lateSession`,
/// `new-session` and `kill-session`), which the UI tests' session listing applies to the ones it was given.
final class SimulatedSessionChanges: @unchecked Sendable {
    static let shared = SimulatedSessionChanges()
    private let lock = NSLock()
    private var made: [String] = []
    private var killed: Set<String> = []

    func make(_ name: String) { lock.withLock { made.append(name); killed.remove(name) } }
    func kill(_ name: String) { lock.withLock { _ = killed.insert(name) } }

    /// `names` and the sessions made since, less those killed.
    func applied(to names: [String]) -> [String] {
        lock.withLock { (names + made.filter { !names.contains($0) }).filter { !killed.contains($0) } }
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

    private var identityQueries = 0
    /// How many times a client asked which server and session it is on (`TmuxServerIdentity.queryCommand`).
    var identityQueryCount: Int { lock.withLock { identityQueries } }
    func countIdentityQuery() { lock.withLock { identityQueries += 1 } }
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

    private(set) var windows: [Window]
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
    private(set) var clientSize: (columns: Int, rows: Int)?
    /// How many times the windows changed size for the client, so the transport knows to redraw the panes.
    private(set) var resizes = 0
    /// The width a wider second client holds the windows at once it attaches (`Redraw.wideClientAfter`).
    private var wideClientColumns: Int?
    /// The redraws the panes' programs make (`VOICEMUX_UI_TEST_TMUX_REDRAW`).
    var redraw = Redraw()
    /// Panes the client paused for a recapture (`refresh-client -A '%<pane>:pause'`), until it continues them: tmux
    /// sends none of their output meanwhile.
    var clientPausedPanes: Set<UInt64> = []
    /// Lines the busy pane streamed after its scrollback, by pane, which follow its numbered lines.
    private var streamedLines: [UInt64: Int] = [:]
    /// Panes on their alternate screen, as a full-screen program puts them (`Redraw.alternateAfter`).
    private(set) var alternatePanes: Set<UInt64> = []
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
    private var longLinePrinted = 0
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

    /// A 4 by 4 PNG, which `uploadsPicture` sends.
    static let picturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEUlEQVR4nGP477AAjhiI4wAAELEd8eb41x8AAAAASUVORK5CYII="

    /// An 8 by 40 PNG, pink at the top to purple at the bottom, which `uploadsTallPicture` sends.
    static let tallPicturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAoEAIAAAAcUfCpAAAAaklEQVQ4y82UwQ3AIAwDQeqfTMlwfMpIdI/SsEIPyRH8T7Flm+xea2vp97umec8DAK99ECj4glySeU/Qw62XxIEHeQiRRAGWg7x8AXvAF0LKB3PAHg4sX0BwGzmgTcs9zEN/PgTslE+6hwWq95Fo8F9xcQAAAABJRU5ErkJggg=="

    /// The upload of picture `id`, a virtual placement 12 cells by 3, wrapped for tmux's passthrough and written as
    /// tmux writes `%output`: control characters and backslashes in three-digit octal.
    static func pictureUpload(id: UInt8, tall: Bool = false, interleaved: Bool = false) -> String {
        let png = tall ? tallPicturePNG : picturePNG
        let command = "\u{1b}_Ga=T,U=1,q=2,f=100,i=\(id),c=12,r=3;\(png)\u{1b}\\"
        var wrapped = "\u{1b}Ptmux;" + command.replacingOccurrences(of: "\u{1b}", with: "\u{1b}\u{1b}") + "\u{1b}\\"
        if interleaved, let semicolon = wrapped.firstIndex(of: ";"), let payload = wrapped[semicolon...].dropFirst().firstIndex(of: ";") {
            // Mid-payload: a synchronized frame with a title and a link, each ended by `ESC \`, and some text.
            let frame = "\u{1b}[?2026h\u{1b}[2K\u{1b}[1A\u{1b}]0;* Claude\u{1b}\\\u{1b}]8;;https://example.com/\u{1b}\\docs"
                + "\u{1b}]8;;\u{1b}\\ * thinking\r\n\u{1b}[?2026l"
            let middle = wrapped.index(payload, offsetBy: png.count / 2)
            wrapped.insert(contentsOf: frame, at: middle)
        }
        return controlEscaped(wrapped)
    }

    /// Picture `id`'s upload in two chunks, each its own passthrough as `kitty-img` sends them, escaped for
    /// `%output`: between them the pane is mid-upload.
    static func pictureUploadInTwo(id: UInt8) -> (first: String, last: String) {
        let half = picturePNG.count / 8 * 4
        func passthrough(_ command: String) -> String {
            controlEscaped("\u{1b}Ptmux;\u{1b}\u{1b}_G" + command + "\u{1b}\u{1b}\\\u{1b}\\")
        }
        return (
            passthrough("a=T,U=1,q=2,f=100,i=\(id),m=1;" + picturePNG.prefix(half)),
            passthrough("m=0;" + picturePNG.dropFirst(half))
        )
    }

    /// `text` as tmux writes a pane's output in `%output`: control bytes and backslashes as octal escapes.
    static func controlEscaped(_ text: String) -> String {
        text.utf8.map { byte in
            byte < 0x20 || byte == UInt8(ascii: "\\")
                ? "\\" + String(repeating: "0", count: 3 - String(byte, radix: 8).count) + String(byte, radix: 8)
                : String(UnicodeScalar(byte))
        }.joined()
    }

    /// The link between the server and the client (`VOICEMUX_UI_TEST_TMUX_NETWORK`); nil delivers at once.
    var network: SimulatedNetwork?
    /// A recorded program's output the busy pane plays, each part at its time from the start, over and over
    /// (`VOICEMUX_UI_TEST_TMUX_REPLAY`, a sanitized fixture's path: JSON lines of `{"t": <ms>, "d": <%output data>}`).
    var replay: [(at: Duration, data: String)] = []
    /// Each pane's live region (`Redraw.inkRows`), its rows as last drawn, below its numbered lines.
    private(set) var liveRegions: [UInt64: [String]] = [:]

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
    private var paneTitles: [UInt64: String] = [:]
    /// The key bindings: tmux's default prefix and prefix table, or with `VOICEMUX_UI_TEST_TMUX_KEYS=custom` a
    /// config that moves the prefix to Ctrl+A and binds a few keys of its own (`customKeys`).
    var keys = SimulatedTmuxKeys.defaults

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

    /// The `number`th line `pane` prints: it names both, then runs to `lineWidth` when that is set, with the
    /// line's number all along it, so every row it wraps to is its own, and ends with `lineEnd` when that fits.
    func line(_ number: Int, of pane: UInt64) -> String {
        let text = "pane \(pane) line \(number)"
        guard let lineWidth, lineWidth > text.count else { return text }
        let words = " more of line \(number)"
        let end = lineWidth - text.count > lineEnd.count ? lineEnd : ""
        let body = String((text + String(repeating: words, count: lineWidth / words.count + 1)).prefix(lineWidth - end.count))
        return body + end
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
            let upload = uploadsPicture
                ? Self.pictureUpload(id: lostPictureID, tall: uploadsTallPicture, interleaved: interleavesPictureFrame) : ""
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
            // tmux 3.1 can't pause a pane, so the client recaptures without; from 3.2 it pauses the pane first.
            return ("", redraw.pausesForRecaptures ? "3.4\n" : "3.1\n")
        case "display-message" where command.contains("#{@voicemux-rev}"):
            // The plugin's revision, which never changes: the options are read once, on attach.
            return ("", "1\n")
        case "display-message" where command.contains("#{client_name}") && command.contains("#{session_id}"):
            // The menu's own client and session, as the other-clients query reads them.
            return ("", "\(clientName)\t$42\n")
        case "list-clients" where command.contains("#{client_name}") && command.contains("#{session_id}"):
            // This client and any others, all on the one session.
            return ("", ([clientName] + otherClientNames).map { "\($0)\t$42\n" }.joined())
        case "display-message" where command.contains("#{client_name}"):
            return ("", clientName + "\n")
        case "display-message" where command.contains("#{session_name}"):
            return ("", sessionName + "\n")
        case "rename-session":
            if let name = name(in: command) { sessionName = name }
            return ("", "")
        case "detach-client":
            if let name = name(in: command) { otherClientNames.removeAll { $0 == name } }
            return ("", "")
        case "kill-session":
            // The attached session goes on, simulated; tmux answers all the same. Another session goes, and tmux 3.8
            // says the sessions changed before the killed session's window goes.
            guard let name = name(in: command).map({ $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }),
                  name != sessionName
            else { return ("", "") }
            SimulatedSessionChanges.shared.kill(name)
            return ("%sessions-changed\n%unlinked-window-close @\(Self.madeSessionWindowID)\n", "")
        case "display-message" where command.contains("#{session_created}"):
            store.countIdentityQuery()
            let identity = Self.identity
            let fields = answersIdentityQuery
                ? "\(identity.serverPID) $\(identity.sessionID) \(identity.sessionCreated)" : "  "
            return ("", "\(TmuxServerIdentity.linePrefix) \(fields)\n")
        case "display-message" where command.contains("#{session_id}"):
            return ("", "$42\n")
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
        case "show-options" where words.count == 3 && words[1] == "-gv":
            // One option's value, for the client's key bindings.
            return ("", keys.options[words[2]].map { $0 + "\n" } ?? "")
        case "list-keys" where words.count == 3 && words[1] == "-T":
            return ("", words[2] == "prefix" ? keys.prefixTable : "")
        case "split-window":
            return (split(words), "")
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
            return ("", windows.flatMap { window in
                window.panes.enumerated().map { position, pane in
                    "%\(pane) \(window.index) \(position)\t\(paneAgentStates[pane] ?? "")\t\(paneCommand(of: pane))\t\(paneTitles[pane] ?? paneCommand(of: pane))\n"
                }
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
        case "refresh-client" where words.contains("-A"):
            return ("", pauseOrContinue(words))
        case "capture-pane" where rulerWidths != nil:
            return ("", rulerCapture(words))
        case "capture-pane" where hasPrinted && scrollbackLines > 0:
            return ("", capture(words))
        case "list-panes":
            let shown = target(words, "@").map { id in windows.filter { $0.id == id } } ?? windows
            return ("", shown.flatMap { window in window.panes.map { paneRecord($0, in: window) } }.joined())
        case "new-window":
            return (newWindow(named: name(in: command)), "")
        case "select-window":
            return (target(words, "@").map { select($0) } ?? "", "")
        case "select-pane" where words.contains("-T"):
            // A title, and only that: tmux doesn't select the pane it titles.
            if let pane = target(words, "%"), windows.contains(where: { $0.panes.contains(pane) }), let title = name(in: command) {
                paneTitles[pane] = title
            }
            return ("", "")
        case "select-pane" where words.contains(where: { ["-L", "-R", "-U", "-D"].contains($0) }):
            // The simulated layout is side by side: left and up are the pane before, right and down the one after.
            let back = words.contains("-L") || words.contains("-U")
            guard let from = target(words, "%") ?? windows.first(where: { $0.id == activeWindow }).map(activePane(of:)),
                  let window = windows.first(where: { $0.panes.contains(from) }),
                  let position = window.panes.firstIndex(of: from)
            else { return ("", "") }
            let next = back ? position - 1 : position + 1
            guard window.panes.indices.contains(next) else { return ("", "") }
            return (selectPane(window.panes[next]), "")
        case "select-pane":
            // tmux keeps a zoomed window zoomed, on the newly selected pane, only with -Z.
            return (target(words, "%").map { selectPane($0, keepingZoom: words.contains("-Z")) } ?? "", "")
        case "resize-pane":
            return (resizePane(words), "")
        case "kill-pane":
            return (target(words, "%").map { killPane($0) } ?? "", "")
        case "kill-window":
            return (target(words, "@").map { killWindow($0) } ?? "", "")
        case "new-session" where words.contains("-d"):
            // Another session, which this client doesn't attach to: tmux 3.8 tells it of the session's window,
            // unlinked from its own session, then that the sessions changed.
            guard let name = name(in: command) else { return ("", "") }
            SimulatedSessionChanges.shared.make(name)
            return ("%unlinked-window-add @\(Self.madeSessionWindowID)\n%sessions-changed\n", "")
        case "join-pane":
            guard let pane = source(words, "%"), let beside = target(words, "%") else { return ("", "") }
            return (joinPane(pane, beside: beside), "")
        case "move-window":
            // `-t :N`: the window takes number N, which tmux refuses when another window has it.
            guard let id = source(words, "@"), let flag = words.firstIndex(of: "-t"), flag + 1 < words.count,
                  words[flag + 1].first == ":", let index = Int(words[flag + 1].dropFirst()),
                  let position = windows.firstIndex(where: { $0.id == id }),
                  !windows.contains(where: { $0.index == index })
            else { return ("", "") }
            windows[position].index = index
            windows.sort { $0.index < $1.index }
            // As tmux 3.8 tells it: the window's new link is added and its old one closed, though the session
            // still has it. The client's window stays the active one.
            return ("%window-add @\(id)\n%session-window-changed $42 @\(activeWindow)\n%window-close @\(id)\n", "")
        case "swap-window":
            // Each window takes the other's number and keeps its id. tmux 3.8's client stays on a window number,
            // not a window: without `-d` it keeps its number, now perhaps another window's, and tells nothing;
            // with `-d` it takes the target's old number, now the source window's, and tells only when that
            // number differs from the one it was on.
            guard let first = source(words, "@"), let second = target(words, "@"),
                  let a = windows.firstIndex(where: { $0.id == first }),
                  let b = windows.firstIndex(where: { $0.id == second })
            else { return ("", "") }
            let shownIndex = windows.first { $0.id == activeWindow }?.index
            let targetIndex = windows[b].index
            (windows[a].index, windows[b].index) = (windows[b].index, windows[a].index)
            windows.sort { $0.index < $1.index }
            guard words.contains("-d") else {
                if let holder = windows.first(where: { $0.index == shownIndex }) { activeWindow = holder.id }
                return ("", "")
            }
            activeWindow = first
            return (targetIndex == shownIndex ? "" : "%session-window-changed $42 @\(first)\n", "")
        case "select-layout":
            // The simulated layout is always side by side; tmux reports the change all the same.
            guard let id = target(words, "@"), let window = windows.first(where: { $0.id == id }) else { return ("", "") }
            return (layoutChange(window), "")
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
        // The cursor waits on an empty row below the lines, or at the end of a live region's last row.
        let cursorRow = liveRegions[pane] == nil ? 1 : 0
        let onScreen = Array(lines.suffix(screenRows - cursorRow)) + (cursorRow == 1 ? [""] : [])
        let history = Array(lines.dropLast(screenRows - cursorRow))
        if words.contains("-a") || words.contains("-P") { return "" }
        guard words.contains("-E") else { return onScreen.map { $0 + "\n" }.joined() }
        var shown = isHistoryShort ? Array(history.suffix(Self.lateHistoryTail)) : history
        if let start = words.firstIndex(of: "-S"), start + 1 < words.count,
           let limit = Int(words[start + 1].dropFirst()), words[start + 1] != "-" {
            shown = Array(shown.suffix(limit))
        }
        return shown.map { $0 + "\n" }.joined()
    }

    /// The ruler program's screen as it last drew it, at the width it drew at, above the row its cursor waits on; it
    /// has no history, nor an alternate screen saved or output pending. Ink's box (`Redraw.inkBoxDelay`) likewise.
    private func rulerCapture(_ words: [String]) -> String {
        guard !words.contains("-E"), !words.contains("-a"), !words.contains("-P"),
              let pane = target(words, "%"), let width = rulerWidths?[pane]
        else { return "" }
        if redraw.inkBoxDelay != nil { return inkScreen(width: width).map { $0 + "\n" }.joined() }
        return String(repeating: String(repeating: "=", count: width) + "\n", count: rows - 1) + "\n"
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
            + (liveRegions[pane] ?? [])
        guard let lostPictureID, pane == windows.first?.panes.first else { return numbered }
        let picture = "\u{1b}[38;5;\(lostPictureID)m" + String(repeating: "\u{10EEEE}", count: 12) + "\u{1b}[39m"
        return numbered + ["$ kitty-img photo.png"] + Array(repeating: picture, count: 3)
            + (1...12).flatMap { wrapped("after \($0)") }
    }

    /// Every window to the size the client last sent, which `clientSizeHold` held back until now, with the
    /// `%layout-change` tmux sends for each. Nothing is printed again: the panes' programs draw nothing for it.
    mutating func takeClientSize() -> String {
        clientSizeHold = nil
        guard let clientSize else { return "" }
        let width = max(clientSize.columns, wideClientColumns ?? 0)
        guard width != columns || clientSize.rows != rows else { return "" }
        columns = width
        rows = clientSize.rows
        resizes += 1
        return windows.map(layoutChange).joined()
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
        guard followsClientSize, clientSizeHold != .whole else { return "" }
        let height = clientSizeHold == .rows ? rows : size[1]
        guard width != columns || height != rows else { return "" }
        columns = width
        rows = height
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

    /// `refresh-client -A '%<pane>:pause'` or `':continue'`, which a client sends around a recapture: tmux pauses the
    /// pane, saying `%pause` inside the command's reply, and sends nothing of it until the continue, which it answers
    /// with `%continue`. Any other `-A` request changes nothing.
    private mutating func pauseOrContinue(_ words: [String]) -> String {
        guard let flag = words.firstIndex(of: "-A"), flag + 1 < words.count else { return "" }
        let request = unquoted(words[flag + 1]).split(separator: ":")
        guard request.count == 2, request[0].first == "%", let pane = UInt64(request[0].dropFirst()) else { return "" }
        switch request[1] {
        case "pause":
            clientPausedPanes.insert(pane)
            return "%pause %\(pane)\n"
        case "continue":
            clientPausedPanes.remove(pane)
            return "%continue %\(pane)\n"
        default:
            return ""
        }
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
        // tmux 3.8 unzooms the window before it moves the zoom with -Z, and says so: the window's split layout
        // comes first, then the new pane, then the zoom on it, all in one write.
        var notifications = ""
        if wasZoomed, changed, keepingZoom {
            windows[index].zoomed = false
            notifications += layoutChange(windows[index])
            windows[index].zoomed = true
        }
        activePanes[windows[index].id] = pane
        if !keepingZoom { windows[index].zoomed = false }
        let window = windows[index]
        // As tmux does: the pane becomes its window's active pane, and no other window shows.
        notifications += "%window-pane-changed @\(window.id) %\(pane)\n"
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

    /// `split-window [-h|-v] [-t %pane]`: a new pane after the target, the active pane of the window on screen
    /// without one, which becomes its window's active pane, as in tmux.
    private mutating func split(_ words: [String]) -> String {
        let pane = target(words, "%") ?? windows.first { $0.id == activeWindow }.map(activePane(of:))
        guard let pane, let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        let new = (windows.flatMap(\.panes).max() ?? 0) + 1
        let position = windows[index].panes.firstIndex(of: pane).map { $0 + 1 } ?? windows[index].panes.count
        windows[index].panes.insert(new, at: position)
        activePanes[windows[index].id] = new
        return layoutChange(windows[index]) + "%window-pane-changed @\(windows[index].id) %\(new)\n"
    }

    private mutating func killPane(_ pane: UInt64) -> String {
        guard let index = windows.firstIndex(where: { $0.panes.contains(pane) }) else { return "" }
        windows[index].panes.removeAll { $0 == pane }
        paneTitles[pane] = nil
        let window = windows[index]
        if activePanes[window.id] == pane { activePanes[window.id] = nil }
        guard window.panes.isEmpty else { return layoutChange(window) }
        return killWindow(window.id)
    }

    /// `join-pane -d -s pane -t beside`: `pane` leaves its window, which closes if it was its last, and takes the
    /// place after `beside` in that pane's window, with a `%layout-change` for each window that changed.
    private mutating func joinPane(_ pane: UInt64, beside: UInt64) -> String {
        guard pane != beside,
              let from = windows.firstIndex(where: { $0.panes.contains(pane) }),
              windows.contains(where: { $0.panes.contains(beside) })
        else { return "" }
        windows[from].panes.removeAll { $0 == pane }
        let source = windows[from]
        if activePanes[source.id] == pane { activePanes[source.id] = nil }
        guard let to = windows.firstIndex(where: { $0.panes.contains(beside) }),
              let position = windows[to].panes.firstIndex(of: beside)
        else { return "" }
        windows[to].panes.insert(pane, at: position + 1)
        let target = windows[to]
        if source.id == target.id { return layoutChange(target) }
        let left = source.panes.isEmpty ? killWindow(source.id) : layoutChange(source)
        return left + layoutChange(target)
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
        let width = width(of: pane, in: window)
        let alternate = alternatePanes.contains(pane)
        // After printing its scrollback, the cursor waits under the last line, on the bottom row once the lines
        // fill the pane, and the rest is history. Grown taller, tmux keeps it under the last line. A full-screen
        // program leaves it on its last row.
        let printed = hasPrinted && scrollbackLines > 0
        let cursorY = alternate ? rows - 1 : printed ? min(printedRows(of: pane).count, rows - 1) : 0
        let history = printed ? max(windows.isEmpty ? 0 : printedRows(of: pane).count - (rows - 1), 0) : 0
        return "%\(pane);\(width);\(rows);0;\(cursorY);1;;;;\(alternate ? 1 : 0);4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(history);0;\(rows - 1);8,16;\(paneCommand(of: pane));/home/demo\n"
    }

    /// How wide tmux has `pane` of `window`: the window's width when it fills it, its share of it side by side else.
    private func width(of pane: UInt64, in window: Window) -> Int {
        let fills = window.panes.count == 1 || (isZoomed(window) && activePane(of: window) == pane)
        let widths = columnWidths(window.panes.count)
        return fills ? columns : window.panes.firstIndex(of: pane).map { widths[$0] } ?? columns
    }

    /// Every pane's width, by pane id.
    var paneWidths: [UInt64: Int] {
        Dictionary(uniqueKeysWithValues: windows.flatMap { window in
            window.panes.map { ($0, width(of: $0, in: window)) }
        })
    }

    /// `pane`'s ruler program drawing its screen at `width` (`Redraw.rulerDelay`): home and clear, then a row of `=` as
    /// wide as the pane on every row but the last, where the cursor waits. Claude Code's (`Redraw.inkBoxDelay`) clears
    /// the screen and history and draws its box, inside a synchronized update.
    func rulerScreen(of pane: UInt64, width: Int) -> String {
        if redraw.inkBoxDelay != nil {
            let screen = inkScreen(width: width).joined(separator: "\\015\\012")
            return "%output %\(pane) " + Self.beginSynchronizedUpdate + Self.fullClear + screen
                + Self.endSynchronizedUpdate + "\n"
        }
        let row = String(repeating: "=", count: width)
        let screen = Array(repeating: row, count: rows - 1).joined(separator: "\\015\\012")
        return "%output %\(pane) \\033[H\\033[2J" + screen + "\\015\\012\n"
    }

    /// Claude Code's screen as Ink draws it at `width`: its reply's text wrapped at the width, each row full, then its
    /// input box as wide. Ink breaks the rows itself, so a pane shown wider than the width it drew at has them end
    /// short of its right edge, which the terminal can't join up.
    func inkScreen(width: Int) -> [String] {
        let width = max(width, 4)
        let words = Array(String(repeating: "Ink wraps this reply at the width it has. ", count: rows * width / 40 + 1))
        let text = (0..<max(rows - 4, 1)).map { row in String(words[row * width..<(row + 1) * width]) }
        let border = String(repeating: "─", count: width - 2)
        let prompt = "│ > " + String(repeating: " ", count: max(width - 5, 0)) + "│"
        return text + ["╭" + border + "╮", prompt, "╰" + border + "╯"]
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

    /// What the pane `command` sends `input` to prints back, when panes echo their input (`echoesInput`), as
    /// `%output`: printable ASCII as it is, any other byte in tmux's octal escape. Empty otherwise.
    func echo(of input: Data, in command: String) -> String {
        let words = command.split(separator: " ").map(String.init)
        guard echoesInput, !input.isEmpty, let pane = target(words, "%") else { return "" }
        let text = input.map { byte in
            (0x20..<0x7f).contains(byte) && byte != UInt8(ascii: "\\")
                ? String(UnicodeScalar(byte)) : String(format: "\\%03o", byte)
        }.joined()
        return "%output %\(pane) \(text)\n"
    }

    /// The id after `-t` when it has `prefix`: `-t @2` is window 2, `-t %4` pane 4.
    /// A single-quoted tmux word's text.
    private func unquoted(_ word: String) -> String {
        word.count >= 2 && word.hasPrefix("'") && word.hasSuffix("'") ? String(word.dropFirst().dropLast()) : word
    }

    /// The id after `-s`, as `target` reads `-t`'s.
    private func source(_ words: [String], _ prefix: Character) -> UInt64? {
        guard let flag = words.firstIndex(of: "-s"), flag + 1 < words.count else { return nil }
        let value = words[flag + 1]
        guard value.first == prefix else { return nil }
        return UInt64(value.dropFirst())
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
        /// `ink_live=<rows>`: the busy pane draws a live region of this many rows at its bottom, as Claude Code (Ink)
        /// does: every frame goes up over the region erasing each row, prints the lines streamed since the last frame,
        /// and draws the region again (a spinner, a box, a hint), `inkFPS` times a second.
        var inkRows: Int?
        /// `ink_hidden_cursor`: every live region frame hides the terminal's cursor, as a program that draws its own
        /// input line's cursor does, so the pane's frames show no cursor at all.
        var inkHidesCursor = false
        /// `ink_fps=<n>`: the live region's frames a second.
        var inkFPS = 15
        /// `ink_stream=<n>`: numbered lines a second the live region's frames print above it.
        var inkStream = 4.0
        /// `alt=<editor|repaint|pager|burst>`: the busy pane runs a full-screen program on its alternate screen,
        /// modelled by what it does, not by name (`AlternateProgram`), `altFPS` frames a second.
        var altProgram: AlternateProgram?
        /// `alt_fps=<n>`: the alternate-screen program's frames a second.
        var altFPS = 10
        /// `alt_chunks=<n>:<ms>[:footer]`: the program's repaint for a new width reaches the client in `n` parts,
        /// this long apart, as a slow or lossy link delivers it, instead of all at once; with `footer` the program
        /// draws its last row first, then its body, as htop and lazygit do.
        var altChunks: AltChunks?
        struct AltChunks: Sendable, Equatable {
            let count: Int
            let gap: Duration
            var footerFirst = false
        }
        /// `alt_toggle=<s>`: the program runs this long, quits back to the shell's primary screen for as long, and
        /// runs again, over and over; nil runs it for good.
        var altToggle: Double?
        /// `appends=<n>`: the busy pane prints this many numbered lines a second, in a part every `appendInterval`.
        var appendRate: Double?
        /// `long_line=<n>`: the busy pane prints long lines (`lineWidth` long, 80 without it) this many characters a
        /// second, in a part every `appendInterval`, so its cursor walks along the rows with no input.
        var longLineRate: Double?
        /// `region_clear=<s>`: every this often the appending pane erases its bottom `regionClearRows` rows and prints
        /// them again, as a progress display does.
        var regionClearEvery: Duration?
        /// `sync`: every frame of the live region, the alternate screen and the region clear goes inside its own
        /// synchronized update (DEC mode 2026).
        var syncFrames = false
        /// `rulers=<ms>`: every pane runs a full-screen program that draws its rows as wide as the pane (a ruler of
        /// `=`), as a TUI does, and draws them again this long after tmux gives the pane a new width. A zoomed window's
        /// hidden pane keeps its split width, so a switch to it shows its rows at that width until it draws again.
        var rulerDelay: Duration?
        /// `ink_box=<ms>`: every pane runs Claude Code (Ink) on its primary screen, which draws its input box as wide as
        /// the pane and, this long after tmux gives the pane a new width, clears the screen and history and draws it
        /// again inside a synchronized update. Like `rulers`, a zoomed window's hidden pane shows its box at the split
        /// width until it draws again.
        var inkBoxDelay: Duration?
        /// The delay before a pane's program draws again at a new width (`rulers` or `ink_box`), nil for neither.
        var widthRedrawDelay: Duration? { rulerDelay ?? inkBoxDelay }

        /// The program tmux names for a pane whose redraws model one that reprints on the primary screen: pi for
        /// `rulers`, Claude Code for `ink_live` and `ink_box`. Every pane's, as the busy pane is whichever is active.
        var program: String? {
            if rulerDelay != nil { return "pi" }
            if inkRows != nil || inkBoxDelay != nil { return "claude" }
            return nil
        }
        /// `pause_every=<s>`: tmux pauses the busy pane this often, as a slow link makes it (`pause-after`): `%pause`,
        /// then nothing from the pane until the client recaptures it.
        var pauseEvery: Duration?
        /// `client_pause`: the server is tmux 3.4, so the client pauses a pane before it recaptures it, which tmux
        /// answers with `%pause` and, at the client's continue, `%continue`, sending none of the pane's output between.
        var clientPause = false
        /// `recapture_delay=<ms>`: a paused pane's capture is answered this much later, as a slow server's was, and every
        /// reply after it waits for it. Implies `client_pause`.
        var recaptureDelay: Duration?
        /// Whether the client pauses a pane for its recapture (`client_pause`, `recapture_delay`).
        var pausesForRecaptures: Bool { clientPause || recaptureDelay != nil }
        /// How often the appending pane prints its next part.
        var appendInterval: Duration = .milliseconds(50)
        /// The rows a region clear erases and prints again.
        static let regionClearRows = 10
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
                case "ink_live": inkRows = value.map { max(Int($0), 5) }
                case "ink_hidden_cursor": inkHidesCursor = true
                case "ink_fps": inkFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? inkFPS
                case "ink_stream": inkStream = value ?? inkStream
                case "alt": altProgram = parts.count > 1 ? AlternateProgram(rawValue: parts[1]) : nil
                case "alt_chunks":
                    let fields = parts.count > 1 ? parts[1].split(separator: ":") : []
                    let chunk = fields.prefix(2).compactMap { Int($0) }
                    altChunks = chunk.count == 2 && chunk[0] > 1 && chunk[1] >= 0
                        ? AltChunks(
                            count: chunk[0], gap: .milliseconds(chunk[1]), footerFirst: fields.dropFirst(2).first == "footer"
                        ) : nil
                case "alt_fps": altFPS = value.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? altFPS
                case "alt_toggle": altToggle = value
                case "appends": appendRate = value
                case "long_line": longLineRate = value
                case "region_clear": regionClearEvery = value.map { .seconds($0) }
                case "sync": syncFrames = true
                case "pause_every": pauseEvery = value.map { .seconds($0) }
                case "client_pause": clientPause = true
                case "recapture_delay": recaptureDelay = value.map { .milliseconds($0) }
                case "rulers": rulerDelay = value.map { .milliseconds($0) }
                case "ink_box": inkBoxDelay = value.map { .milliseconds($0) }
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

    /// `alternateScreen(of:width:)` in the parts `Redraw.altChunks` sends it in, the clear with the first rows (after
    /// the last row, with `footerFirst`); one part when it isn't set.
    func alternateScreenParts(of pane: UInt64, width: Int) -> [String] {
        guard let chunks = redraw.altChunks, rows > 1 else { return [alternateScreen(of: pane, width: width)] }
        var all = (1...rows).map { row in "\\033[\(row);1H" + String("pane \(pane) alternate row \(row)".prefix(width)) }
        if chunks.footerFirst { all.insert(all.removeLast(), at: 0) }
        let size = (all.count + chunks.count - 1) / chunks.count
        let parts = stride(from: 0, to: all.count, by: size).map { all[$0..<min($0 + size, all.count)].joined() }
        return ["\\033[H\\033[2J" + parts[0]] + parts.dropFirst()
    }

    /// A full-screen program's screen at the windows' size (or `width`): cleared, then each row placed and written,
    /// cut to the width so no row wraps and the screen never scrolls.
    func alternateScreen(of pane: UInt64, width: Int? = nil) -> String {
        "\\033[H\\033[2J" + (1...max(rows, 1)).map { row in
            "\\033[\(row);1H" + String("pane \(pane) alternate row \(row)".prefix(width ?? columns))
        }.joined()
    }

    /// The busy pane's live region at its `tick`th frame (`Redraw.inkRows`): from the second frame on, up over the
    /// region's rows erasing each, then the numbered lines due since the last frame, then the region again, the cursor
    /// left at the end of its last row; inside a synchronized update with `Redraw.syncFrames`.
    mutating func inkFrame(_ tick: Int) -> String {
        guard let regionRows = redraw.inkRows else { return "" }
        let pane = busyPane
        let erase = liveRegions[pane] == nil
            ? "" : "\\015" + String(repeating: "\\033[2K\\033[1A", count: regionRows - 1) + "\\033[2K\\033[G"
        let due = Self.due(tick, rate: redraw.inkStream, perSecond: redraw.inkFPS)
        var printed = ""
        for _ in 0..<due {
            streamedLines[pane, default: 0] += 1
            printed += line(lineCount(of: pane), of: pane) + "\\015\\012"
        }
        let region = inkRegion(tick, rows: regionRows)
        liveRegions[pane] = region
        let hide = redraw.inkHidesCursor ? "\\033[?25l" : ""
        return "%output %\(pane) " + synchronized(hide + erase + printed + region.joined(separator: "\\015\\012")) + "\n"
    }

    /// The rows of a live region like Claude Code's, `rows` of them, each shorter than the windows' width so none
    /// wraps: a spinner with the time, an empty row, a box of task rows and an input row, and a hint. No row says
    /// `line`, so the soak's probe never takes one for a numbered line.
    func inkRegion(_ tick: Int, rows: Int) -> [String] {
        let width = max(min(columns - 1, 60), 12)
        let frame = Self.spinnerFrames[tick % Self.spinnerFrames.count]
        let border = String(repeating: "─", count: width - 2)
        let tasks = (0..<max(rows - 5, 0)).map { task in
            "│ " + (task == tick / 30 % max(rows - 5, 1) ? "◼" : "◻") + " task \(task + 1) step \(tick / 7)"
        }
        let all = ["\(frame) Working… (\(tick / max(redraw.inkFPS, 1))s · esc to interrupt)", "", "╭" + border + "╮"]
            + tasks + ["│ > ", "╰" + border + "╯"]
        return Array(all.prefix(rows)).map { String($0.prefix(width)) }
    }

    /// A full-screen program on the alternate screen, by what it does to the terminal.
    enum AlternateProgram: String, Sendable, CaseIterable {
        /// Like vim: enters with mode 1049 (saving the cursor and clearing), draws its screen, then edits it a cell
        /// range at a time with cursor addressing and updates its status row.
        case editor
        /// Like htop or top: enters with 1049 and writes every row again each frame.
        case repaint
        /// Like less: enters with 1047 (or 47 on every other entry), no clear on entry or exit, draws a page and
        /// moves it a row a frame; leaving shows the primary screen as it was.
        case pager
        /// Enters, draws its screen and leaves, all within one output burst, as a program that fails at once does.
        case burst

        /// Its enter and leave sequences on its `entry`th run.
        func modes(entry: Int) -> (enter: String, leave: String) {
            switch self {
            case .pager:
                let mode = entry.isMultiple(of: 2) ? "1047" : "47"
                return ("\\033[?\(mode)h", "\\033[?\(mode)l")
            case .editor, .repaint, .burst:
                return (SimulatedTmuxServer.enterAlternateScreen, SimulatedTmuxServer.leaveAlternateScreen)
            }
        }
    }

    /// The first row of every simulated alternate screen starts with this, so the soak's probe can tell where the
    /// program's screen is laid out (`GhosttyScrollFrame.alternateTopRow`) without knowing which program runs.
    static let alternateTopMarker = "alt1 "

    /// The busy pane's alternate-screen program at its `tick`th frame (`Redraw.altProgram`): it enters on its run's
    /// first frame, draws, and with `Redraw.altToggle` quits for as long as it ran, then runs again.
    mutating func alternateFrame(_ tick: Int) -> String {
        guard let program = redraw.altProgram else { return "" }
        let pane = busyPane
        let span = redraw.altToggle.map { max(Int($0 * Double(redraw.altFPS)), 1) }
        let run = span.map { tick / $0 } ?? 0
        let first = span.map { tick % $0 == 0 } ?? (tick == 0)
        let modes = program.modes(entry: run / 2)
        if program == .burst {
            // Once a run, all at once.
            guard first, run.isMultiple(of: 2) else { return "" }
            return "%output %\(pane) " + modes.enter + "\\033[H\\033[2J" + alternateRows(tick, program) + modes.leave
                + "\n"
        }
        if !run.isMultiple(of: 2) {
            // Quit for now: back to the primary screen once, and the shell's prompt row again.
            guard alternatePanes.remove(pane) != nil else { return "" }
            return "%output %\(pane) " + modes.leave + (program == .pager ? "" : "\\015\\033[2K") + "\n"
        }
        let enters = alternatePanes.insert(pane).inserted
        let enter = enters ? modes.enter + (program == .pager ? "" : "\\033[H\\033[2J") : ""
        let body: String
        switch program {
        case .editor where !enters:
            // One edit on a row, then the status row, each addressed.
            let row = 2 + tick % max(rows - 2, 1)
            body = "\\033[\(row);6H" + "edit \(tick)" + "\\033[K" + "\\033[\(rows);1H" + "-- INSERT -- \(tick)" + "\\033[K"
                + "\\033[\(row);10H"
        case .pager where !enters:
            body = "\\033[H" + alternateRows(tick, program)
        default:
            body = (program == .pager ? "\\033[H" : "") + alternateRows(tick, program)
        }
        return "%output %\(pane) " + enter + synchronized(body) + "\n"
    }

    /// Every row of the alternate screen, each placed by cursor addressing and cut to the width, so it never wraps
    /// or scrolls; the first starts with `alternateTopMarker`.
    func alternateRows(_ tick: Int, _ program: AlternateProgram) -> String {
        let width = max(columns - 1, 8)
        return (1...max(rows, 1)).map { row in
            let text: String
            switch program {
            case .repaint:
                let load = (tick * 7 + row * 13) % 100
                text = "alt\(row) [" + String(repeating: "|", count: load * max(width - 24, 0) / 100) + "\(load)%] t\(tick)"
            case .pager:
                text = "alt\(row) page row \(row + tick)"
            case .editor, .burst:
                text = row == 1 ? "alt1 file" : row == rows ? "\"file\" \(rows)L" : "alt\(row) ~ text \(row)"
            }
            return "\\033[\(row);1H" + String(text.prefix(width)) + "\\033[K"
        }.joined()
    }

    /// The appending pane's `tick`th part (`Redraw.appendRate`): the numbered lines due since the last.
    mutating func appendPart(_ tick: Int) -> String {
        guard let rate = redraw.appendRate else { return "" }
        let perSecond = max(Int(Duration.seconds(1) / redraw.appendInterval), 1)
        let pane = busyPane
        let due = Self.due(tick, rate: rate, perSecond: perSecond)
        guard due > 0 else { return "" }
        let text = (0..<due).map { _ in
            streamedLines[pane, default: 0] += 1
            return line(lineCount(of: pane), of: pane) + "\\015\\012"
        }.joined()
        return "%output %\(pane) " + text + "\n"
    }

    /// The busy pane's `tick`th part of its long lines (`Redraw.longLineRate`): the characters due since the last,
    /// with a line break after each line's last.
    mutating func longLinePart(_ tick: Int) -> String {
        guard let rate = redraw.longLineRate else { return "" }
        let perSecond = max(Int(Duration.seconds(1) / redraw.appendInterval), 1)
        let width = max(lineWidth ?? 80, 1)
        var due = Self.due(tick, rate: rate, perSecond: perSecond)
        var text = ""
        while due > 0 {
            let count = min(due, width - longLinePrinted)
            text += String(repeating: "=", count: count)
            longLinePrinted += count
            due -= count
            if longLinePrinted == width {
                text += "\\015\\012"
                longLinePrinted = 0
            }
        }
        return text.isEmpty ? "" : "%output %\(busyPane) " + text + "\n"
    }

    /// The appending pane's bottom `Redraw.regionClearRows` lines erased (up from the cursor's empty row, then to
    /// the end of the screen) and printed again.
    func regionClear() -> String {
        let pane = busyPane
        let count = min(Redraw.regionClearRows, lineCount(of: pane))
        guard count > 0 else { return "" }
        let last = lineCount(of: pane)
        let lines = ((last - count + 1)...last).map { line($0, of: pane) + "\\015\\012" }.joined()
        return "%output %\(pane) " + synchronized("\\033[\(count)A\\033[J" + lines) + "\n"
    }

    /// A replay fixture's parts, in order; none when it can't be read.
    static func replayParts(atPath path: String) -> [(at: Duration, data: String)] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return replayParts(text)
    }

    static func replayParts(_ text: String) -> [(at: Duration, data: String)] {
        struct Part: Decodable {
            let t: Int
            let d: String
        }
        return text.split(separator: "\n").compactMap { line in
            (try? JSONDecoder().decode(Part.self, from: Data(line.utf8))).map { (.milliseconds($0.t), $0.d) }
        }
    }

    /// `text` inside a synchronized update when `Redraw.syncFrames` is set.
    private func synchronized(_ text: String) -> String {
        redraw.syncFrames ? Self.beginSynchronizedUpdate + text + Self.endSynchronizedUpdate : text
    }

    /// How many of something `rate` a second are due at the `tick`th of `perSecond` frames a second.
    static func due(_ tick: Int, rate: Double, perSecond: Int) -> Int {
        let per = Double(max(perSecond, 1))
        return Int(Double(tick + 1) * rate / per) - Int(Double(tick) * rate / per)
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
/// A slow, uneven link for the scroll soak (`VOICEMUX_UI_TEST_TMUX_NETWORK`, a comma-separated list such as
/// `seed=7,latency=50-400,coalesce=0.3,stall=0.03:1000-2000`): each send takes a latency from the range, in ms;
/// with `coalesce`'s chance it rides with the send before it, still on its way, so many arrive in one read; with
/// `stall`'s chance it waits a stall from the range instead, and everything after it with it. Seeded, so a run
/// repeats.
struct SimulatedNetwork: Sendable, Equatable {
    var latency: ClosedRange<Int> = 0...0
    var coalesce = 0.0
    var stallChance = 0.0
    var stall: ClosedRange<Int> = 1000...2000
    private var random: SimulatedRandom

    init(seed: UInt64) {
        random = SimulatedRandom(seed: seed)
    }

    /// The link `list` describes, or nil when it names no latency, coalescing or stall.
    init?(list: String) {
        var seed: UInt64 = 1
        var latency: ClosedRange<Int>?
        var coalesce = 0.0
        var stallChance = 0.0
        var stall: ClosedRange<Int> = 1000...2000
        func range(_ text: Substring) -> ClosedRange<Int>? {
            let ends = text.split(separator: "-").compactMap { Int($0) }
            guard let low = ends.first, let high = ends.last, low >= 0, high >= low else { return nil }
            return low...high
        }
        for item in list.split(separator: ",") {
            let parts = item.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "seed": seed = UInt64(parts[1]) ?? seed
            case "latency": latency = range(parts[1])
            case "coalesce": coalesce = Double(parts[1]) ?? 0
            case "stall":
                let stallParts = parts[1].split(separator: ":", maxSplits: 1)
                stallChance = Double(stallParts[0]) ?? 0
                if stallParts.count == 2, let given = range(stallParts[1]) { stall = given }
            default: break
            }
        }
        guard latency != nil || coalesce > 0 || stallChance > 0 else { return nil }
        self.init(seed: seed)
        self.latency = latency ?? 0...0
        self.coalesce = coalesce
        self.stallChance = stallChance
        self.stall = stall
    }

    /// The next send's delay.
    mutating func delay() -> Duration {
        let stalls = stallChance > 0 && random.unit() < stallChance
        return .milliseconds(random.int(in: stalls ? stall : latency))
    }

    /// Whether the next send rides with the one before it.
    mutating func joinsBurst() -> Bool {
        coalesce > 0 && random.unit() < coalesce
    }
}

/// SplitMix64: a small seeded generator, the same on every device.
struct SimulatedRandom: Sendable, Equatable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// In [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}
#endif

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
/// The simulated server's key options and prefix table, as `show-options -gv` and `list-keys -T prefix` print them.
struct SimulatedTmuxKeys: Sendable {
    var options: [String: String]
    var prefixTable: String

    /// tmux 3.4's own, in part.
    static let defaults = SimulatedTmuxKeys(
        options: ["prefix": "C-b", "prefix2": "None", "repeat-time": "500"],
        prefixTable: """
        bind-key    -T prefix       C-b                    send-prefix
        bind-key    -T prefix       \\"                     split-window
        bind-key    -T prefix       %                      split-window -h
        bind-key    -T prefix       [                      copy-mode
        bind-key    -T prefix       c                      new-window
        bind-key    -T prefix       n                      next-window
        bind-key    -T prefix       p                      previous-window
        bind-key    -T prefix       z                      resize-pane -Z
        bind-key    -T prefix       d                      detach-client
        bind-key    -T prefix       :                      command-prompt
        bind-key    -T prefix       x                      confirm-before -p "kill-pane #P? (y/n)" kill-pane
        bind-key -r -T prefix       Up                     select-pane -U
        bind-key -r -T prefix       Down                   select-pane -D
        bind-key -r -T prefix       Left                   select-pane -L
        bind-key -r -T prefix       Right                  select-pane -R
        bind-key    -T prefix       MouseDown1Pane         select-pane

        """
    )

    /// A config with `set -g prefix C-a` and its own bindings.
    static let custom = SimulatedTmuxKeys(
        options: ["prefix": "C-a", "prefix2": "None", "repeat-time": "500"],
        prefixTable: """
        bind-key    -T prefix       C-a                    send-prefix
        bind-key    -T prefix       |                      split-window -h
        bind-key    -T prefix       c                      new-window
        bind-key -r -T prefix       h                      select-pane -L
        bind-key    -T prefix       [                      copy-mode
        bind-key    -T prefix       x                      confirm-before -p "kill-pane #P? (y/n)" kill-pane
        bind-key    -T prefix       S                      set-window-option synchronize-panes

        """
    )
}
#endif
