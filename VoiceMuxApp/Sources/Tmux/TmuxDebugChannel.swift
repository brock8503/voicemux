import Foundation

/// Runs one SFTP operation against the session's server.
typealias TmuxDebugSFTP = @Sendable (
    _ operation: @escaping @Sendable (any VoiceMuxSFTPUploadClient) async throws -> Void
) async throws -> Void

/// The client debug stream for one tmux session: while its server's "Share debug info" switch is on, the lines
/// VoiceMuxLog writes go to `.cache/voicemux/debug/<client>/app.log` on the server about once a second, and a
/// `voicemux-shot` request (the `@voicemux-shot-<client>` option) gets the app's window as `shots/<id>.png`, or
/// `shots/<id>.error` with the reason.
///
/// Lines are held while the session is away, under `TmuxDebugLogBuffer`'s caps, and sent after it attaches again.
/// Off, it stops at once: the feed and the shot subscription go and held lines are dropped. It never reads or sets
/// `@voicemux-rev` and runs whatever the server's tmux config switch says.
@MainActor
final class TmuxDebugChannel {
    /// The server's switch, allowed by the build (`DebugShare`).
    var isEnabled = false { didSet { if isEnabled != oldValue, !isStopped { enabledChanged() } } }
    /// The session has finished attaching.
    var isAttached = false { didSet { if isAttached != oldValue, !isStopped { reconcile() } } }
    var run: @MainActor (String) async throws -> String
    /// Called each time the feed starts, after it has subscribed: the session writes the launch line again then, so
    /// the server's log opens with it.
    var onFeedStart: (@MainActor () -> Void)?

    let sftp: TmuxDebugSFTP
    let snapshot: @MainActor () -> TmuxDebugShot
    private let subscribeFeed: (@escaping @Sendable (String) -> Void) -> UUID
    private let unsubscribeFeed: (UUID) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    /// Logs the first failed send of a run of failures (`TmuxDebugLineInbox.ownFailureEvent`).
    private let logSendFailure: (any Error) -> Void
    let flushInterval: Duration
    /// The lines not sent yet; a reconnect's channel takes over the one before it's (`stop`).
    let inbox: TmuxDebugLineInbox

    private var feedID: UUID?
    /// This attach's client key, once tmux has named the client.
    private(set) var clientKey: String?
    private var attachTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    /// Bumped by every attach, detach and switch change; work begun under an older one stops.
    private(set) var generation = 0
    var directoriesReady = false
    /// The remote log's size as the last append left it; nil until read on this attach.
    var remoteLogSize: Int64?
    /// Whether the last send failed, so a run of failures logs once.
    private var isFailing = false
    private var isStopped = false
    var answeredRequests: [String] = []

    init(
        run: @escaping @MainActor (String) async throws -> String,
        sftp: @escaping TmuxDebugSFTP,
        subscribeFeed: @escaping (@escaping @Sendable (String) -> Void) -> UUID,
        unsubscribeFeed: @escaping (UUID) -> Void,
        snapshot: @escaping @MainActor () -> TmuxDebugShot,
        inbox: TmuxDebugLineInbox = TmuxDebugLineInbox(),
        flushInterval: Duration = .seconds(1),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        logSendFailure: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.warning(.tmux, TmuxDebugLineInbox.ownFailureEvent, error: error)
        }
    ) {
        self.inbox = inbox
        self.logSendFailure = logSendFailure
        self.run = run
        self.sftp = sftp
        self.subscribeFeed = subscribeFeed
        self.unsubscribeFeed = unsubscribeFeed
        self.snapshot = snapshot
        self.flushInterval = flushInterval
        self.sleep = sleep
    }

    /// Whether the channel sends: on and attached, with the client named.
    var isActive: Bool { isEnabled && isAttached && clientKey != nil }

    /// The session's runtime stopped: nothing more is sent or asked, and the feed goes. Held lines stay in `inbox`
    /// for a reconnect's channel to send.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        if let feedID { unsubscribeFeed(feedID) }
        feedID = nil
        generation += 1
        attachTask?.cancel()
        flushTask?.cancel()
        attachTask = nil
        flushTask = nil
        clientKey = nil
    }

    private func enabledChanged() {
        if isEnabled {
            let inbox = inbox
            feedID = subscribeFeed { line in inbox.add(line) }
            onFeedStart?()
        } else {
            if let feedID { unsubscribeFeed(feedID) }
            feedID = nil
            inbox.removeAll()
        }
        VoiceMuxLog.info(.tmux, "debugStream.switch", ["on": isEnabled])
        reconcile()
    }

    private func reconcile() {
        generation += 1
        attachTask?.cancel()
        flushTask?.cancel()
        attachTask = nil
        flushTask = nil
        let wasSubscribed = clientKey != nil
        clientKey = nil
        directoriesReady = false
        remoteLogSize = nil
        if isEnabled, isAttached {
            attachTask = Task { [weak self] in await self?.attach() }
        } else if wasSubscribed, isAttached {
            let run = run
            Task { @MainActor in
                do {
                    _ = try await run(TmuxDebugPaths.unsubscribeCommand)
                } catch {
                    VoiceMuxLog.warning(.tmux, "debugStream.unsubscribeFailed", error: error)
                }
            }
        }
    }

    private func attach() async {
        let generation = generation
        do {
            let client = try await run(TmuxClientAnnouncer.clientNameCommand)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard generation == self.generation else { return }
            guard let key = TmuxDebugPaths.clientKey(forClient: client) else {
                VoiceMuxLog.warning(.tmux, "debugStream.noClientKey")
                return
            }
            clientKey = key
            _ = try await run(TmuxDebugPaths.subscribeCommand(key: key))
            guard generation == self.generation else { return }
            VoiceMuxLog.info(.tmux, "debugStream.attached")
            flushTask = Task { [weak self] in await self?.flushLoop(generation: generation) }
        } catch is CancellationError {
            return
        } catch {
            // Not subscribed, so it neither sends nor answers until the next attach.
            if generation == self.generation { clientKey = nil }
            VoiceMuxLog.warning(.tmux, "debugStream.attachFailed", error: error)
        }
    }

    private func flushLoop(generation: Int) async {
        while generation == self.generation, !Task.isCancelled {
            do {
                try await sleep(flushInterval)
            } catch {
                return
            }
            guard generation == self.generation else { return }
            await flush()
        }
    }

    /// Sends the held lines once: rotating `app.log` first when this batch would take it past 5 MB.
    func flush() async {
        guard isActive, let key = clientKey, let batch = inbox.takeBatch() else { return }
        let generation = generation
        let data = Data(batch.utf8)
        do {
            try await prepareDirectories(key: key)
            let knownSize = try await currentLogSize(key: key)
            let rotate = knownSize > 0 && knownSize + Int64(data.count) > TmuxDebugPaths.rotationBytes
            let size = try await appendLog(data, key: key, rotate: rotate)
            guard generation == self.generation else { return }
            remoteLogSize = size
            if isFailing {
                isFailing = false
                VoiceMuxLog.info(.tmux, "debugStream.sendResumed")
            }
        } catch {
            guard generation == self.generation else { return }
            inbox.putBack(batch)
            directoriesReady = false
            remoteLogSize = nil
            if !isFailing {
                isFailing = true
                logSendFailure(error)
            }
        }
    }

    private func currentLogSize(key: String) async throws -> Int64 {
        if let remoteLogSize { return remoteLogSize }
        let path = TmuxDebugPaths.log(key: key)
        let box = TmuxDebugValueBox<Int64>()
        try await sftp { client in box.value = try await client.fileSize(atPath: path) ?? 0 }
        let size = box.value ?? 0
        remoteLogSize = size
        return size
    }

    private func appendLog(_ data: Data, key: String, rotate: Bool) async throws -> Int64 {
        let log = TmuxDebugPaths.log(key: key)
        let previous = TmuxDebugPaths.previousLog(key: key)
        let box = TmuxDebugValueBox<Int64>()
        try await sftp { client in
            if rotate {
                try await client.removeFileIfExists(atPath: previous)
                try await client.renameFile(from: log, to: previous)
            }
            box.value = try await client.appendData(data, toFileAtPath: log)
        }
        if rotate { VoiceMuxLog.info(.tmux, "debugStream.rotated") }
        return box.value ?? 0
    }

    /// Makes the client's folders, once per attach. A mkdir refused for a folder that exists is fine; any other
    /// refusal shows up as the append's failure.
    func prepareDirectories(key: String) async throws {
        guard !directoriesReady else { return }
        let directories = TmuxDebugPaths.directories(key: key)
        try await sftp { client in
            for directory in directories {
                _ = try await client.makeDirectory(atPath: directory)
            }
        }
        directoriesReady = true
    }
}

/// One value an SFTP operation hands back out of its `@Sendable` closure.
final class TmuxDebugValueBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
