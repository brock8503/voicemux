import Foundation

/// Reads a server's `@voicemux-*` tmux options over the control connection once it is attached, then keeps
/// them current: it polls the plugin's `@voicemux-rev` option and reads the options again only when that
/// revision changes. Polling runs only while the app is active.
///
/// On tmux 3.2 and later the revision is pushed instead: after its first read the monitor subscribes to
/// `@voicemux-rev` (`refresh-client -B`), and once tmux takes that, polling stops and each change it reports
/// reads the options again. tmux 3.1 refuses the subscription with a `%error` reply, and polling stays for the
/// attach; any other failure to subscribe is logged and tried again on the next forced read. The subscription
/// belongs to this client, so each start (a new attach) subscribes again and polls until it succeeds. The
/// first read comes after the attach, so the subscription is sent once the client takes commands, when
/// tmux's first report of the value can't be dropped.
@MainActor
final class TmuxConfigMonitor {
    nonisolated static let readCommand = "show-options -g"
    nonisolated static let revisionCommand = "display-message -p '#{@voicemux-rev}'"
    nonisolated static let subscriptionName = "voicemux-rev"
    nonisolated static let subscribeCommand = "refresh-client -B '\(subscriptionName)::#{@voicemux-rev}'"
    nonisolated static let unsubscribeCommand = "refresh-client -B '\(subscriptionName)'"

    var onOptions: (@MainActor ([String: String]) -> Void)?
    /// Every options read that wasn't dropped: success, or a failure while the revision fetch worked (a dead
    /// link fails both, and an ordinary reconnect shouldn't read as a config that can't be read). Not filtered
    /// like the log, so a failure shows until any good read.
    var onReadResult: (@MainActor (Result<Void, any Error>) -> Void)?

    /// What made a read look at the revision, as the log names it.
    private enum Trigger: String {
        case start, poll, subscription
    }

    private let run: @MainActor (String) async throws -> String
    private let clock: any Clock<Duration>
    private let pollInterval: Duration
    private let logger: VoiceMuxLogger
    /// A poll's revision fetch fails every few seconds while the link is down; this logs it once.
    private let revisionFailures: RepeatedFailureFilter
    /// The options read can fail on every poll too, while the revision fetch works; this logs it once.
    private let readFailures: RepeatedFailureFilter

    private var isRunning = false
    private var isActive = true
    /// The revision the last successful read saw. Nil until one succeeds; an empty string is a real revision
    /// (tmux 3.1, or no plugin loaded), so an empty revision never differs from an empty revision.
    private var lastRevision: String?
    /// The last revision logged as seen, so a revision whose read keeps failing is logged as seen once.
    private var lastSeenRevision: String?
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
        pollInterval: Duration = .seconds(15),
        logger: VoiceMuxLogger = .shared
    ) {
        self.run = run
        self.clock = clock
        self.pollInterval = pollInterval
        self.logger = logger
        revisionFailures = RepeatedFailureFilter(
            report: { error in logger.log(.warning, .settings, "tmuxConfig.revisionFailed", [:], error: error) },
            reportRecovery: { logger.log(.info, .settings, "tmuxConfig.revisionRecovered", [:]) }
        )
        readFailures = RepeatedFailureFilter(
            report: { error in logger.log(.error, .settings, "tmuxConfig.reloadFailed", [:], error: error) },
            reportRecovery: { logger.log(.info, .settings, "tmuxConfig.reloadRecovered", [:]) }
        )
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
        lastSeenRevision = nil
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
            await self?.readNow(token: token, force: true, trigger: .subscription)
        }
    }

    func stop() {
        isRunning = false
        invalidateReads()
        stopPollTimer()
    }

    /// Stops for good while the attach goes on, as when the server's tmux config is switched off: the
    /// subscription tmux took is dropped too, so the server reports no more changes to this client.
    func turnOff() {
        let wasSubscribed = isSubscribed
        stop()
        isSubscribed = false
        guard wasSubscribed else { return }
        let run = run
        let logger = logger
        Task {
            do {
                _ = try await run(Self.unsubscribeCommand)
                logger.log(.info, .tmux, "tmuxConfig.unsubscribed", [:])
            } catch {
                logger.log(.warning, .tmux, "tmuxConfig.unsubscribeFailed", [:], error: error)
            }
        }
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
            await self?.readNow(token: token, force: true, trigger: .start)
            await self?.subscribeIfNeeded(token: token)
        }
        if isActive, !isSubscribed { startPollTimer(token: token) }
    }

    /// Asks tmux to push the revision. Taken, polling stops. Refused by tmux (a `%error` reply, tmux before
    /// 3.2), polling carries on for this attach. Any other failure polls too, and the next forced read asks again.
    private func subscribeIfNeeded(token: Int) async {
        guard token == generation, isRunning, !isSubscribed, !subscriptionRefused else { return }
        do {
            _ = try await run(Self.subscribeCommand)
        } catch {
            guard token == generation else { return }
            if case TmuxCommandError.commandFailed = error {
                subscriptionRefused = true
                logger.log(.info, .tmux, "tmuxConfig.subscriptionRefused", ["fallback": "poll"], error: error)
            } else if !(error is CancellationError) {
                logger.log(.error, .tmux, "tmuxConfig.subscribeFailed", [:], error: error)
            }
            return
        }
        guard token == generation, isRunning else { return }
        isSubscribed = true
        logger.log(.info, .tmux, "tmuxConfig.subscribed", [:])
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
                await self.readNow(token: token, force: false, trigger: .poll)
            }
        }
    }

    private func stopPollTimer() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// The one read path. Asks for the revision and reads the options when it changed, or whenever `force`
    /// is set. A failed revision fetch skips a poll's read, and a failed read reports nothing; both leave
    /// the last revision alone, so the next poll tries again. Each is logged once until it succeeds again,
    /// and a revision is logged as seen once however often its read fails.
    private func readNow(token: Int, force: Bool, trigger: Trigger) async {
        readsInFlight += 1
        defer {
            readsInFlight -= 1
            if rereadRequested, token == generation, isRunning {
                rereadRequested = false
                forcedReadTask = Task { [weak self] in
                    await self?.readNow(token: token, force: true, trigger: .subscription)
                }
            }
        }
        let revision: String?
        do {
            revision = try await run(Self.revisionCommand).trimmingCharacters(in: .whitespacesAndNewlines)
            if token == generation { revisionFailures.recovered() }
        } catch {
            revision = nil
            if token == generation, !(error is CancellationError) { revisionFailures.failed(error) }
        }
        guard token == generation else { return }
        if !force {
            guard let revision, revision != lastRevision else { return }
        }
        if let revision, revision != lastRevision, revision != lastSeenRevision {
            lastSeenRevision = revision
            logger.log(.info, .settings, "tmuxConfig.changeSeen", [
                "revision": revision,
                "previous": lastRevision ?? "none",
                "via": trigger.rawValue,
            ])
        }
        let reply: String
        do {
            reply = try await run(Self.readCommand)
        } catch {
            guard token == generation, !(error is CancellationError) else { return }
            reportReadFailure(error, revisionFetched: revision != nil)
            return
        }
        guard token == generation else { return }
        readFailures.recovered()
        lastRevision = revision
        onOptions?(TmuxOptionLineParser.voiceMuxOptions(fromShowOptionsReply: reply))
        onReadResult?(.success(()))
    }

    /// Logged once per run; shown only when the revision fetch worked and the link held, since a link lost on
    /// an ordinary reconnect isn't a config that can't be read.
    private func reportReadFailure(_ error: any Error, revisionFetched: Bool) {
        readFailures.failed(error)
        if revisionFetched, !Self.isLinkLoss(error) { onReadResult?(.failure(error)) }
    }

    /// The controller fails outstanding replies with these on a transport close or `%exit`.
    nonisolated static func isLinkLoss(_ error: any Error) -> Bool {
        guard let error = error as? TmuxCommandError else { return false }
        return error == .connectionLost || error == .sessionUnavailable
    }
}
