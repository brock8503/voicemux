import Foundation

/// Reads a server's `@voicemux-*` tmux options over the control connection once it is attached, then keeps
/// them current: it polls the plugin's `@voicemux-rev` option and reads the options again only when that
/// revision changes. Polling runs only while the app is active.
///
/// On tmux 3.2 and later the revision is pushed instead: after its first read the monitor subscribes to
/// `@voicemux-rev` (`refresh-client -B`), and once tmux takes that, polling stops and each change it reports
/// reads the options again. tmux 3.1 refuses the subscription, and polling stays. The subscription belongs to
/// this client, so each start (a new attach) subscribes again and polls until it succeeds. The first read
/// comes after the attach, so the subscription is sent once the client takes commands, when tmux's first
/// report of the value can't be dropped.
@MainActor
final class TmuxConfigMonitor {
    nonisolated static let readCommand = "show-options -g"
    nonisolated static let revisionCommand = "display-message -p '#{@voicemux-rev}'"
    nonisolated static let subscriptionName = "voicemux-rev"
    nonisolated static let subscribeCommand = "refresh-client -B '\(subscriptionName)::#{@voicemux-rev}'"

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
    /// tmux took the subscription, so changes are pushed and the timer stays off.
    private var isSubscribed = false
    /// tmux refused it (3.1), so this attach keeps polling.
    private var subscriptionRefused = false
    /// A read is running; a change reported meanwhile asks for one more after it instead of a second at once.
    private var readsInFlight = 0
    private var rereadRequested = false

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
        isSubscribed = false
        subscriptionRefused = false
        readAtOnceThenPollIfActive()
    }

    /// A subscription's new value. A new `@voicemux-rev` reads the options again; a change reported while a
    /// read runs makes one read after it.
    func subscriptionChanged(name: String, value: String) {
        guard isRunning, name == Self.subscriptionName else { return }
        if let lastRevision, readsInFlight == 0, value == lastRevision { return }
        if readsInFlight > 0 {
            rereadRequested = true
            return
        }
        let token = generation
        forcedReadTask = Task { [weak self] in
            await self?.readNow(token: token, force: true)
        }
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
            await self?.subscribeIfNeeded(token: token)
        }
        if isActive, !isSubscribed { startPollTimer(token: token) }
    }

    /// Asks tmux to push the revision. Taken, polling stops; refused, it carries on.
    private func subscribeIfNeeded(token: Int) async {
        guard token == generation, isRunning, !isSubscribed, !subscriptionRefused else { return }
        do {
            _ = try await run(Self.subscribeCommand)
        } catch {
            guard token == generation else { return }
            subscriptionRefused = true
            return
        }
        guard token == generation, isRunning else { return }
        isSubscribed = true
        stopPollTimer()
    }

    /// Drops every read in flight and cancels the forced one, without touching the timer.
    private func invalidateReads() {
        generation += 1
        rereadRequested = false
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
        readsInFlight += 1
        defer {
            readsInFlight -= 1
            if rereadRequested, token == generation, isRunning {
                rereadRequested = false
                forcedReadTask = Task { [weak self] in
                    await self?.readNow(token: token, force: true)
                }
            }
        }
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
