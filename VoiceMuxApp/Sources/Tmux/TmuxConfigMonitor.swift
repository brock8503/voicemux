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
    private var pollTask: Task<Void, Never>?
    /// Bumped whenever polling restarts or stops, so a read that was in flight then drops its result.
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
    }

    /// Reads at once, then polls while the app is active.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastRevision = nil
        beginReadingAndPolling()
    }

    func stop() {
        isRunning = false
        stopPolling()
    }

    func appDidBecomeActive() {
        isActive = true
        guard isRunning else { return }
        beginReadingAndPolling()
    }

    func appDidEnterBackground() {
        isActive = false
        guard isRunning else { return }
        stopPolling()
    }

    // MARK: Polling

    private func beginReadingAndPolling() {
        stopPolling()
        let token = generation
        let clock = clock
        let interval = pollInterval
        pollTask = Task { [weak self] in
            await self?.readNow(token: token, force: true)
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard let self else { return }
                await self.readNow(token: token, force: false)
            }
        }
    }

    private func stopPolling() {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Reading

    /// Asks for the revision and reads the options when it changed, or whenever `force` is set. A failure
    /// of either command leaves the last revision alone and reports nothing, so the next poll tries again.
    private func readNow(token: Int, force: Bool) async {
        let revision = (try? await run(Self.revisionCommand))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token == generation else { return }
        if !force, let revision, revision == lastRevision { return }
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
