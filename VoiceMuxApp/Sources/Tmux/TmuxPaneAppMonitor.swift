import Foundation

/// Logs a failure that repeats once: the first, then another only when the failure differs or after a success,
/// so a dropped link does not write a line each time it is retried.
@MainActor
final class RepeatedFailureFilter {
    private let report: (any Error) -> Void
    private var lastFailure: String?

    init(report: @escaping (any Error) -> Void) {
        self.report = report
    }

    func failed(_ error: any Error) {
        let description = String(describing: error)
        guard description != lastFailure else { return }
        lastFailure = description
        report(error)
    }

    func recovered() {
        lastFailure = nil
    }
}

/// Routes tmux's `%subscription-changed` notifications to whoever subscribed, by the subscription's name.
@MainActor
final class TmuxSubscriptionRouter {
    private var handlers: [String: (String) -> Void] = [:]

    func register(_ name: String, _ handler: @escaping (String) -> Void) {
        handlers[name] = handler
    }

    func route(name: String, value: String) {
        handlers[name]?(value)
    }
}

/// Follows the app running in each pane, for the toolbar's profile, without asking tmux on a timer.
///
/// Once the session is attached and the server's config names a profile besides `default`, it subscribes to the
/// app format for every pane (`refresh-client -B`, tmux 3.2 and later); each change tmux reports asks for the
/// panes' apps again (`onChange`). With no such profile it neither subscribes nor polls, since the apps don't
/// matter. tmux 3.1 refuses the subscription; the monitor then polls the focused pane's app only, and only while
/// the session is the one shown and the app is active.
@MainActor
final class TmuxPaneAppMonitor {
    nonisolated static let subscriptionName = "voicemux-app"
    nonisolated static let unsubscribeCommand = "refresh-client -B '\(subscriptionName)'"
    nonisolated static let defaultFormat = "#{pane_current_command}"

    /// The format as it goes into a single-quoted command: one with a single quote can't be quoted, so the
    /// default takes its place.
    nonisolated static func format(_ appFormat: String?) -> String {
        guard let appFormat, !appFormat.contains("'") else { return defaultFormat }
        return appFormat
    }

    nonisolated static func subscribeCommand(appFormat: String?) -> String {
        "refresh-client -B '\(subscriptionName):%*:\(format(appFormat))'"
    }

    nonisolated static func focusedAppCommand(paneID: TmuxPaneID, appFormat: String?) -> String {
        "display-message -p -t %\(paneID.rawValue) '\(format(appFormat))'"
    }

    /// The subscription reports a change: the apps are read again.
    var onChange: (@MainActor () -> Void)?
    /// The poll read the focused pane's app, lowercased and trimmed.
    var onFocusedApp: (@MainActor (TmuxPaneID, String) -> Void)?
    var focusedPaneID: (@MainActor () -> TmuxPaneID?)?
    var run: @MainActor (String) async throws -> String

    /// The session has finished attaching.
    var isAttached = false { didSet { if isAttached != oldValue { reconcile() } } }
    /// The server's config names a profile other than `default`.
    var wantsApps = false { didSet { if wantsApps != oldValue { reconcile() } } }
    var appFormat: String? { didSet { if appFormat != oldValue { reconcile() } } }
    /// The root shows this session.
    var isSelected = false { didSet { if isSelected != oldValue { reconcile() } } }
    /// The app is in the foreground and active.
    var isAppActive = true { didSet { if isAppActive != oldValue { reconcile() } } }

    private enum Phase { case idle, subscribing, subscribed, refused }

    private let clock: any Clock<Duration>
    private let pollInterval: Duration
    private let failures: RepeatedFailureFilter
    private let logRefusal: (any Error) -> Void
    private var phase = Phase.idle
    private var subscribedFormat: String?
    private var generation = 0
    private var pollTask: Task<Void, Never>?

    init(
        run: @escaping @MainActor (String) async throws -> String,
        clock: any Clock<Duration> = ContinuousClock(),
        pollInterval: Duration = .seconds(3),
        failures: RepeatedFailureFilter = RepeatedFailureFilter { error in
            VoiceMuxLog.error(.tmux, "paneApps.commandFailed", error: error)
        },
        logRefusal: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.info(.tmux, "paneApps.subscriptionRefused", ["fallback": "poll", "error": String(describing: error)])
        }
    ) {
        self.run = run
        self.clock = clock
        self.pollInterval = pollInterval
        self.failures = failures
        self.logRefusal = logRefusal
    }

    deinit {
        pollTask?.cancel()
    }

    /// A subscription's new value.
    func subscriptionChanged(name: String, value: String) {
        guard name == Self.subscriptionName, phase == .subscribed || phase == .subscribing else { return }
        onChange?()
    }

    private func reconcile() {
        guard isAttached, wantsApps else {
            tearDown()
            return
        }
        let format = Self.format(appFormat)
        switch phase {
        case .idle:
            subscribe(format: format)
        case .subscribing, .subscribed:
            if format != subscribedFormat { subscribe(format: format) }
        case .refused:
            break
        }
        updatePoll()
    }

    private func tearDown() {
        let wasSubscribed = phase == .subscribed || phase == .subscribing
        generation += 1
        stopPoll()
        phase = .idle
        subscribedFormat = nil
        // A subscription belongs to the attach; only a client still attached has one to remove.
        guard wasSubscribed, isAttached else { return }
        Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.run(Self.unsubscribeCommand) } catch { self.failures.failed(error) }
        }
    }

    private func subscribe(format: String) {
        generation += 1
        let token = generation
        phase = .subscribing
        subscribedFormat = format
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.run(Self.subscribeCommand(appFormat: format))
            } catch {
                guard token == self.generation else { return }
                self.phase = .refused
                self.logRefusal(error)
                self.updatePoll()
                return
            }
            guard token == self.generation else { return }
            self.failures.recovered()
            self.phase = .subscribed
            self.stopPoll()
            // The first report of the value may have gone by before the subscription took.
            self.onChange?()
        }
    }

    /// The fallback poll runs only when the subscription was refused, the session is shown and the app is active.
    private func updatePoll() {
        guard phase == .refused, isSelected, isAppActive, isAttached, wantsApps else {
            stopPoll()
            return
        }
        guard pollTask == nil else { return }
        let clock = clock
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard let self else { return }
                await self.pollFocusedPane()
            }
        }
    }

    private func stopPoll() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollFocusedPane() async {
        guard let paneID = focusedPaneID?() else { return }
        let token = generation
        do {
            let reply = try await run(Self.focusedAppCommand(paneID: paneID, appFormat: appFormat))
            guard token == generation, !Task.isCancelled else { return }
            failures.recovered()
            let app = reply.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !app.isEmpty { onFocusedApp?(paneID, app) }
        } catch {
            guard token == generation else { return }
            failures.failed(error)
        }
    }
}
