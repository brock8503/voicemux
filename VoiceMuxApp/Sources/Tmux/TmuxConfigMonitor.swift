import Foundation

/// Reads a server's `@voicemux-*` tmux options over the control connection once it is attached, then keeps
/// them current: it polls the plugin's `@voicemux-rev` option and reads the options again only when that
/// revision changes. Polling runs only while the app is active.
///
/// Polling is one replaceable source of "the options may have changed". `readNow` is the single read path,
/// and `startPolling` and `stopPolling` are the only places the timer task lives, so another source (a tmux
/// subscription) can call `readNow` and switch polling off without touching the rest.
@MainActor
final class TmuxConfigMonitor {
    nonisolated static let readCommand = "show-options -g"
    nonisolated static let revisionCommand = "display-message -p '#{@voicemux-rev}'"

    var onOptions: (@MainActor ([String: String]) -> Void)?

    private let run: @MainActor (String) async throws -> String
    private let clock: any Clock<Duration>
    private let pollInterval: Duration

    private var isRunning = false
    private var isActive = true
    /// The revision the last successful read saw. Nil until one succeeds; an empty string is a real revision
    /// (tmux 3.1, or no plugin loaded), so an empty revision never differs from an empty revision.
    private var lastRevision: String?
    /// The timer that asks for the revision. Stopping it leaves reads alone.
    private var pollTask: Task<Void, Never>?
    /// A start or foreground read, which runs on its own so the timer can stop without dropping it.
    private var forcedReadTask: Task<Void, Never>?
    /// Bumped whenever reads must be dropped (stop, background, a newer forced read), so a read that was in
    /// flight then reports nothing.
    private var generation = 0

    init(
        run: @escaping @MainActor (String) async throws -> String,
        clock: any Clock<Duration> = ContinuousClock(),
        pollInterval: Duration = .seconds(15)
    ) {
        self.run = run
        self.clock = clock
        self.pollInterval = pollInterval
    }

    deinit {
        pollTask?.cancel()
        forcedReadTask?.cancel()
    }

    /// Reads at once, then polls while the app is active. While it is not active it reads once and waits
    /// for `appDidBecomeActive`.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastRevision = nil
        readAtOnceThenPollIfActive()
    }

    func stop() {
        isRunning = false
        invalidateReads()
        stopPollTimer()
    }

    func appDidBecomeActive() {
        isActive = true
        guard isRunning else { return }
        readAtOnceThenPollIfActive()
    }

    /// Reads at once whatever the revision, as when the server's tmux config is switched back on. A stopped
    /// monitor reads nothing.
    func readAgain() {
        guard isRunning else { return }
        readAtOnceThenPollIfActive()
    }

    func appDidEnterBackground() {
        isActive = false
        guard isRunning else { return }
        invalidateReads()
        stopPollTimer()
    }

    // MARK: Reads and the poll timer

    private func readAtOnceThenPollIfActive() {
        invalidateReads()
        stopPollTimer()
        let token = generation
        forcedReadTask = Task { [weak self] in
            await self?.readNow(token: token, force: true)
        }
        if isActive { startPollTimer(token: token) }
    }

    /// Drops every read in flight and cancels the forced one, without touching the timer.
    private func invalidateReads() {
        generation += 1
        forcedReadTask?.cancel()
        forcedReadTask = nil
    }

    private func startPollTimer(token: Int) {
        let clock = clock
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard let self else { return }
                await self.readNow(token: token, force: false)
            }
        }
    }

    private func stopPollTimer() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// The one read path. Asks for the revision and reads the options when it changed, or whenever `force`
    /// is set. A failed revision fetch skips a poll's read, and a failed read reports nothing; both leave
    /// the last revision alone, so the next poll tries again.
    private func readNow(token: Int, force: Bool) async {
        let revision = (try? await run(Self.revisionCommand))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token == generation else { return }
        if !force {
            guard let revision, revision != lastRevision else { return }
        }
        let reply: String
        do {
            reply = try await run(Self.readCommand)
        } catch {
            return
        }
        guard token == generation else { return }
        lastRevision = revision
        onOptions?(TmuxOptionLineParser.voiceMuxOptions(fromShowOptionsReply: reply))
    }
}
