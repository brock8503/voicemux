@preconcurrency import Citadel
@preconcurrency import Crypto
import Foundation
import NIO
import NIOConcurrencyHelpers
@preconcurrency import NIOSSH

/// What a server connection carries. Terminal work and bulk transfers use separate connections: SSH sends every
/// channel down one TCP stream in order, so an upload's queued megabytes would sit ahead of each keystroke, and a
/// preview's download ahead of each screen update.
enum VoiceMuxSSHConnectionPurpose: String, Hashable, Sendable {
    /// tmux control, discovery, access checks.
    case interactive
    /// Attachment uploads, file and page previews, live-web forwards.
    case transfer
}

/// What holds a lease on a pooled connection, for the lease's debug log: a connection kept open names its holder.
enum VoiceMuxSSHRootConsumer: String, Sendable {
    case tmuxControl = "tmux_control"
    /// A command run and read back: discovery, checks, shell history.
    case exec
    case sftp
    case liveForward = "live_forward"
    case keyInstall = "key_install"
    case other
}

struct VoiceMuxSSHRootKey: Hashable, Sendable {
    let serverID: SavedServer.ID
    let host: String
    let port: Int
    let username: String
    let purpose: VoiceMuxSSHConnectionPurpose
    private let authFingerprint: String

    init(target: SessionTarget, purpose: VoiceMuxSSHConnectionPurpose) {
        self.serverID = target.server.id
        self.host = target.server.host
        self.port = target.server.port
        self.username = target.sshAuth.username
        self.purpose = purpose
        self.authFingerprint = target.sshAuth.authFingerprint
    }
}

struct VoiceMuxSSHRootConfiguration: Sendable {
    let host: String
    let port: Int
    let authenticationMethod: @Sendable () throws -> SSHAuthenticationMethod
    let hostKeyValidator: SSHHostKeyValidator
    let connectTimeout: TimeAmount
    let authenticationTimeout: TimeAmount
    let onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)?

    init(
        host: String,
        port: Int,
        authenticationMethod: @escaping @Sendable () throws -> SSHAuthenticationMethod,
        hostKeyValidator: SSHHostKeyValidator,
        connectTimeout: TimeAmount,
        authenticationTimeout: TimeAmount? = nil,
        onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)? = nil
    ) {
        self.host = host
        self.port = port
        self.authenticationMethod = authenticationMethod
        self.hostKeyValidator = hostKeyValidator
        self.connectTimeout = connectTimeout
        self.authenticationTimeout = authenticationTimeout ?? connectTimeout
        self.onTailscaleSSHCheck = onTailscaleSSHCheck
    }
}

struct VoiceMuxSSHDirectTCPIPTarget: Equatable, Sendable {
    let host: String
    let port: Int

    init(host: String, port: Int) throws {
        guard !host.isEmpty else {
            throw VoiceMuxSSHDirectTCPIPTargetError.invalidHost
        }
        guard (1...Int(UInt16.max)).contains(port) else {
            throw VoiceMuxSSHDirectTCPIPTargetError.invalidPort(port)
        }

        self.host = host
        self.port = port
    }

    func channelType(originatorAddress: SocketAddress) -> SSHChannelType {
        .directTCPIP(.init(
            targetHost: host,
            targetPort: port,
            originatorAddress: originatorAddress
        ))
    }
}

enum VoiceMuxSSHDirectTCPIPTargetError: Error, Equatable, Sendable {
    case invalidHost
    case invalidPort(Int)
}

enum VoiceMuxSSHRootReadiness: Equatable, Sendable {
    case connecting
    case ready

    var traceValue: String {
        switch self {
        case .connecting:
            "connecting"
        case .ready:
            "ready"
        }
    }
}

struct VoiceMuxSSHRootServiceSnapshot: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let generation: UUID
        let readiness: VoiceMuxSSHRootReadiness
        let activeLeaseCount: Int
        let reservationCount: Int
        let isIdleCloseScheduled: Bool
        let isRefusingSessions: Bool
    }

    /// Roots evicted from the pool that still have live leases
    /// draining (multi-lease invalidation).
    let retiredCount: Int

    fileprivate let entries: [VoiceMuxSSHRootKey: [Entry]]

    var entryCount: Int {
        entries.values.reduce(0) { $0 + $1.count }
    }

    /// The key's first connection, the one new consumers try first.
    func entry(for key: VoiceMuxSSHRootKey) -> Entry? {
        entries[key]?.first
    }

    /// The key's connections, in the order new consumers try them.
    func entries(for key: VoiceMuxSSHRootKey) -> [Entry] {
        entries[key] ?? []
    }
}

/// Why VoiceMux closed a connection that stopped answering, so the sessions on it can say so when they reconnect.
enum VoiceMuxSSHRootCloseCause: Equatable, Sendable {
    /// It went quiet and didn't answer the keepalive's probe.
    case keepalive
    /// It didn't answer the check that a network path change runs (Wi-Fi to cellular, the network coming back).
    case pathChange

    /// The cause a check run for `checkReason` gives a connection it closes; nil for a check whose close is an
    /// ordinary loss, such as the one on returning to the foreground.
    init?(checkReason: String) {
        switch checkReason {
        case "keepalive": self = .keepalive
        case VoiceMuxSSHRootService.networkCheckReason: self = .pathChange
        default: return nil
        }
    }
}

final class VoiceMuxSSHRoot: @unchecked Sendable {
    /// How long a session open may wait while nothing at all arrives from the server before the connection counts
    /// as dead. An open can wait longer on a connection
    /// that is busy (behind a slow link's queued upload, say), but bytes keep arriving there, so it isn't cut off.
    static let channelOpenDeadline: TimeAmount = .seconds(10)

    let rootChannel: Channel
    private let childChannelOpener: VoiceMuxSSHChildChannelOpener
    /// When bytes last arrived from the server on this connection, whatever channel they were for.
    private let inboundActivity: VoiceMuxLastActivity
    private let keepaliveTask = NIOLockedValueBox<Task<Void, Never>?>(nil)
    private let closedFor = NIOLockedValueBox<VoiceMuxSSHRootCloseCause?>(nil)
    /// One liveness probe at a time: a check asked for while one is under way (a path change reported every second
    /// on a stalled connection, a keepalive) is answered by that one, not by another channel open stacked behind it.
    private let probe = VoiceMuxSingleFlight()
    /// How many leases the pool has on the connection; nil for one it doesn't share (a dedicated root), which its
    /// owner uses for as long as it's open.
    private let poolLeases = NIOLockedValueBox<Int?>(nil)

    /// The pool's leases on the connection now, as one is taken or given back.
    func notePoolLeases(_ count: Int) {
        poolLeases.withLockedValue { $0 = count }
    }

    /// The sessions on screen this connection serves, each by its holder's own id. Any one makes it a shown
    /// connection, probed after `VoiceMuxSSHKeepalive.shownIdleInterval`; with none it waits the background one.
    private let shownHolders = NIOLockedValueBox<Set<UUID>>([])
    /// Starts the keepalive again (`startKeepalive`'s clock), probing at once or not.
    private let keepaliveStarter = NIOLockedValueBox<(@Sendable (_ probeAtOnce: Bool) -> Void)?>(nil)

    /// Whether `holder`'s session is the one on screen. The first shown session on a connection brings its
    /// keepalive back to the shorter interval at once, probing now if it's been quiet that long already.
    func setServesShownSession(_ shown: Bool, holder: UUID) {
        let becameShown = shownHolders.withLockedValue { holders -> Bool in
            let wasShown = !holders.isEmpty
            if shown { holders.insert(holder) } else { holders.remove(holder) }
            return !wasShown && !holders.isEmpty
        }
        guard becameShown, rootChannel.isActive else { return }
        keepaliveStarter.withLockedValue { $0 }?(true)
    }

    /// Why VoiceMux closed this connection as dead, if it did.
    var closeCause: VoiceMuxSSHRootCloseCause? {
        closedFor.withLockedValue { $0 }
    }

    /// Whether the keepalive closed this connection: it went quiet and didn't answer a probe.
    var closedByKeepalive: Bool {
        closeCause == .keepalive
    }

    fileprivate init(
        rootChannel: Channel,
        childChannelOpener: VoiceMuxSSHChildChannelOpener,
        inboundActivity: VoiceMuxLastActivity
    ) {
        self.rootChannel = rootChannel
        self.childChannelOpener = childChannelOpener
        self.inboundActivity = inboundActivity
    }

    /// Starts probing the connection whenever it goes quiet (`VoiceMuxSSHKeepalive`), until it closes.
    func startKeepalive<C: Clock>(clock: C) where C.Instant == ContinuousClock.Instant {
        let starter: @Sendable (Bool) -> Void = { [weak self] probeAtOnce in
            guard let self else { return }
            let task = Task { [weak self] in
                guard let self else { return }
                await VoiceMuxSSHKeepalive.run(on: self, clock: clock, probeAtOnce: probeAtOnce)
            }
            let previous = self.keepaliveTask.withLockedValue { current in
                defer { current = task }
                return current
            }
            previous?.cancel()
        }
        keepaliveStarter.withLockedValue { $0 = starter }
        starter(false)
    }

    func close() async {
        keepaliveStarter.withLockedValue { $0 = nil }
        keepaliveTask.withLockedValue { task in
            task?.cancel()
            task = nil
        }
        do {
            try await rootChannel.close()
        } catch {
            VoiceMuxLog.closeFailed(.ssh, "root.closeFailed", error: error)
        }
    }

    /// With `readsOnDemand`, the channel delivers data only after `read()`. It is set before the
    /// channel activates, because activation already issues a read when reads are automatic.
    func openSessionChannel(
        trace: VoiceMuxTransportStartupTrace,
        readsOnDemand: Bool = false
    ) async throws -> Channel {
        try await withOpenDeadline(
            { [childChannelOpener, rootChannel] in
                try await childChannelOpener.openSessionChannel(
                    on: rootChannel,
                    trace: trace,
                    readsOnDemand: readsOnDemand
                )
            },
            cleanupLateSuccess: { channel in channel.close(promise: nil) }
        )
    }

    /// No deadline here: the server confirms a forward only once it has reached the forward's target, so a slow
    /// target is no sign of a dead connection.
    func openDirectTCPIPChannel(
        to target: VoiceMuxSSHDirectTCPIPTarget,
        originatorAddress: SocketAddress,
        trace: VoiceMuxTransportStartupTrace,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>
    ) async throws -> Channel {
        try await childChannelOpener.openDirectTCPIPChannel(
            on: rootChannel,
            target: target,
            originatorAddress: originatorAddress,
            trace: trace,
            channelInitializer: channelInitializer
        )
    }

    /// Runs `open` (a session channel open, or a protocol started on one, such as SFTP) under
    /// `channelOpenDeadline`. A connection that gets nothing from the server for that long is closed, so every
    /// session on it fails now and reconnects instead of waiting minutes for TCP to give up; what `open` produces
    /// after that goes to `cleanupLateSuccess`.
    func withOpenDeadline<Value: Sendable>(
        _ open: @escaping @Sendable () async throws -> Value,
        cleanupLateSuccess: @escaping @Sendable (Value) async -> Void,
        closingFor cause: VoiceMuxSSHRootCloseCause? = nil
    ) async throws -> Value {
        do {
            return try await VoiceMuxOperationTimeout.run(
                timeout: Self.channelOpenDeadline,
                timeoutError: VoiceMuxSSHRootServiceError.channelOpenTimedOut,
                extendWhile: { [inboundActivity] windowStart in inboundActivity.hasRecorded(since: windowStart) },
                operation: open,
                cleanupLateSuccess: cleanupLateSuccess
            )
        } catch let error as VoiceMuxSSHRootServiceError where error == .channelOpenTimedOut {
            GhosttyRuntimeTrace.latency("sshRoot.open.unanswered closing")
            // Marked before closing, so sessions see it when their channels end.
            if let cause {
                closedFor.withLockedValue { $0 = cause }
            }
            await close()
            throw error
        }
    }

    /// Whether the connection still answers: opens and closes a session channel. Any answer proves it alive,
    /// including a refusal (the server is at its session limit); an unanswered open closes the connection.
    func checkAlive(reason: String) async {
        await checkAlive(reason: reason, isKeepalive: false)
    }

    private func checkAlive(reason: String, isKeepalive: Bool) async {
        guard rootChannel.isActive else { return }
        let ran = await probe.run { await self.probeAlive(reason: reason, isKeepalive: isKeepalive) }
        if !ran { GhosttyRuntimeTrace.latency("sshRoot.check joined reason=\(reason)") }
    }

    private func probeAlive(reason: String, isKeepalive: Bool) async {
        do {
            let trace = VoiceMuxTransportStartupTrace(flowID: nil)
            let channel = try await withOpenDeadline(
                { [childChannelOpener, rootChannel] in
                    try await childChannelOpener.openSessionChannel(
                        on: rootChannel,
                        trace: trace,
                        readsOnDemand: false
                    )
                },
                cleanupLateSuccess: { channel in channel.close(promise: nil) },
                closingFor: isKeepalive ? .keepalive : VoiceMuxSSHRootCloseCause(checkReason: reason)
            )
            channel.close(promise: nil)
        } catch let error as VoiceMuxSSHRootServiceError where error == .channelOpenTimedOut {
            GhosttyRuntimeTrace.latency("sshRoot.check dead reason=\(reason)")
            VoiceMuxLog.warning(.ssh, "root.unanswered", ["reason": reason], error: error)
        } catch {
            // A refusal is an answer, and any other failure means the connection is already going away.
        }
    }
}

/// How long prewarms leave a server alone after failing to reach it: a minute after the first failure, doubling
/// with each one after it, at most half an hour. A server that's off or out of reach otherwise costs a connection
/// attempt (and its timeout) on every launch and every return to the foreground. A prewarm that reaches it starts
/// over; opening a session is never held back.
struct VoiceMuxPrewarmBackoff<Key: Hashable & Sendable>: Sendable {
    static var firstWait: Duration { .seconds(60) }
    static var longestWait: Duration { .seconds(30 * 60) }

    private var failures: [Key: (count: Int, until: ContinuousClock.Instant)] = [:]

    func allows(_ key: Key, at now: ContinuousClock.Instant) -> Bool {
        failures[key].map { now >= $0.until } ?? true
    }

    /// Records a failed prewarm and returns how long until the next one.
    @discardableResult
    mutating func failed(_ key: Key, at now: ContinuousClock.Instant) -> Duration {
        let count = (failures[key]?.count ?? 0) + 1
        let wait = Self.wait(afterFailures: count)
        failures[key] = (count, now + wait)
        return wait
    }

    mutating func succeeded(_ key: Key) {
        failures[key] = nil
    }

    static func wait(afterFailures count: Int) -> Duration {
        let doublings = min(max(count - 1, 0), 10)
        return min(firstWait * (1 << doublings), longestWait)
    }
}

/// Runs an operation unless one is already under way, for work that only needs doing once at a time.
final class VoiceMuxSingleFlight: Sendable {
    private let isRunning = NIOLockedValueBox(false)

    /// Runs `operation` and returns true, or returns false at once while another call's operation runs.
    func run(_ operation: @Sendable () async -> Void) async -> Bool {
        let claimed = isRunning.withLockedValue { running in
            defer { running = true }
            return !running
        }
        guard claimed else { return false }
        defer { isRunning.withLockedValue { $0 = false } }
        await operation()
        return true
    }
}

extension VoiceMuxSSHRoot: VoiceMuxSSHKeepaliveTarget {
    var isOpen: Bool {
        rootChannel.isActive
    }

    var isInUse: Bool {
        poolLeases.withLockedValue { $0.map { $0 > 0 } ?? true }
    }

    var idleInterval: Duration {
        shownHolders.withLockedValue { $0.isEmpty }
            ? VoiceMuxSSHKeepalive.backgroundIdleInterval
            : VoiceMuxSSHKeepalive.shownIdleInterval
    }

    /// NIODeadline counts uptime, which stops while the device sleeps, while the keepalive waits on a
    /// ContinuousClock, which doesn't. After a suspension this undercounts the idle time, so the first probe can
    /// come up to one interval late; the foreground `checkAlive` covers that case.
    var timeSinceInbound: Duration {
        .nanoseconds((NIODeadline.now() - inboundActivity.lastRecorded).nanoseconds)
    }

    func probeForKeepalive() async {
        await checkAlive(reason: "keepalive", isKeepalive: true)
    }
}

/// First in a connection's pipeline, so it sees every read from the socket.
private final class VoiceMuxSSHInboundActivityHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let activity: VoiceMuxLastActivity

    init(activity: VoiceMuxLastActivity) {
        self.activity = activity
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        activity.record()
        context.fireChannelRead(data)
    }
}

private final class VoiceMuxSSHChildChannelOpener: Sendable {
    /// Used only on the root channel's event loop, which `NIOLoopBound` checks.
    private let sshHandler: NIOLoopBound<NIOSSHHandler>

    init(sshHandler: NIOLoopBound<NIOSSHHandler>) {
        self.sshHandler = sshHandler
    }

    func openSessionChannel(
        on rootChannel: Channel,
        trace: VoiceMuxTransportStartupTrace,
        readsOnDemand: Bool
    ) async throws -> Channel {
        try await openChildChannel(
            on: rootChannel,
            type: .session,
            trace: trace,
            traceStage: "sessionChannel.open",
            channelInitializer: { channel in
                readsOnDemand
                    ? channel.setOption(ChannelOptions.autoRead, value: false)
                    : channel.eventLoop.makeSucceededFuture(())
            }
        )
    }

    func openDirectTCPIPChannel(
        on rootChannel: Channel,
        target: VoiceMuxSSHDirectTCPIPTarget,
        originatorAddress: SocketAddress,
        trace: VoiceMuxTransportStartupTrace,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>
    ) async throws -> Channel {
        try await openChildChannel(
            on: rootChannel,
            type: target.channelType(originatorAddress: originatorAddress),
            trace: trace,
            traceStage: "directTCPIPChannel.open",
            channelInitializer: channelInitializer
        )
    }

    private func openChildChannel(
        on rootChannel: Channel,
        type requestedType: SSHChannelType,
        trace: VoiceMuxTransportStartupTrace,
        traceStage: String,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>
    ) async throws -> Channel {
        try await trace.stage(traceStage) {
            try await rootChannel.eventLoop.flatSubmit { [self, eventLoop = rootChannel.eventLoop] in
                let promise = eventLoop.makePromise(of: Channel.self)
                sshHandler.value.createChannel(
                    promise,
                    channelType: requestedType
                ) { channel, openedType in
                    guard openedType == requestedType else {
                        return channel.eventLoop.makeFailedFuture(
                            VoiceMuxSSHRootServiceError.unsupportedInboundChannel
                        )
                    }

                    return channelInitializer(channel)
                }
                return promise.futureResult.always { _ in
                    // Recorded on the event loop the instant the open
                    // completes: the gap to the trace stage ending is
                    // Swift-concurrency resume lag, not wire time.
                    trace.event("\(traceStage).wireComplete")
                }
            }.get()
        }
    }
}

enum VoiceMuxSSHRootLeaseDisposition: Equatable, Sendable {
    case reusable
    case invalidated
}

enum VoiceMuxSSHRootServiceError: LocalizedError, Equatable, CustomStringConvertible {
    case unsupportedInboundChannel
    case closed
    case stalePreparedRoot
    case channelOpenTimedOut

    var description: String {
        switch self {
        case .unsupportedInboundChannel:
            return "unsupportedInboundChannel"
        case .closed:
            return "closed"
        case .stalePreparedRoot:
            return "stalePreparedRoot"
        case .channelOpenTimedOut:
            return "channelOpenTimedOut"
        }
    }

    var errorDescription: String? {
        switch self {
        case .unsupportedInboundChannel:
            return "VoiceMux received an unexpected SSH channel type."
        case .closed:
            return "The SSH root has already been closed."
        case .stalePreparedRoot:
            return "The prepared SSH root reservation is no longer valid."
        case .channelOpenTimedOut:
            return "The server didn't answer in time."
        }
    }
}

/// Why a session couldn't open on a connection, when another of the pool's connections to the same server may still
/// take it. Nothing has run on the server in either case, so opening again elsewhere is safe.
private enum VoiceMuxSSHSessionOpenFailure {
    /// The server refused the session on this connection; OpenSSH does this at MaxSessions (10 by default) sessions
    /// per connection. The connection itself is fine.
    case refused
    /// The connection went away during the open: it didn't answer and was closed as dead, or it closed for another
    /// reason (a connection check found it dead) while the open waited.
    case connectionLost

    init?(_ error: Error, on root: VoiceMuxSSHRoot) {
        if error is CancellationError {
            // The consumer stopped wanting the session; it goes nowhere else.
            return nil
        } else if let error = error as? NIOSSHError, error.type == .channelSetupRejected {
            self = .refused
        } else if !root.rootChannel.isActive {
            self = .connectionLost
        } else {
            return nil
        }
    }
}

fileprivate final class VoiceMuxSSHRootLease: @unchecked Sendable {
    private let connection: VoiceMuxSSHRoot

    private let pool: VoiceMuxSSHRootService
    private let key: VoiceMuxSSHRootKey
    private let generation: UUID
    private let configuration: VoiceMuxSSHRootConfiguration
    private let consumer: VoiceMuxSSHRootConsumer
    private let lock = NIOLock()
    private var isReleased = false

    init(
        connection: VoiceMuxSSHRoot,
        pool: VoiceMuxSSHRootService,
        key: VoiceMuxSSHRootKey,
        generation: UUID,
        configuration: VoiceMuxSSHRootConfiguration,
        consumer: VoiceMuxSSHRootConsumer
    ) {
        self.connection = connection
        self.pool = pool
        self.key = key
        self.generation = generation
        self.configuration = configuration
        self.consumer = consumer
    }

    func release(_ disposition: VoiceMuxSSHRootLeaseDisposition) async {
        guard markReleased() else { return }

        await pool.releaseConnection(
            connection,
            for: key,
            generation: generation,
            disposition: disposition,
            consumer: consumer
        )
    }

    /// Gives the lease back after the server refused a session on this connection: the connection stays in the
    /// pool, but new consumers go elsewhere until one of its other leases is given back. Returns whether other
    /// leases remain on it, that is, whether the refusal was about the sessions it already carries.
    func releaseAfterRefusal() async -> Bool {
        guard markReleased() else { return false }

        return await pool.releaseConnectionAfterRefusal(
            connection,
            for: key,
            generation: generation,
            consumer: consumer
        )
    }

    /// A place on another of the pool's connections to the same server, signing one in when none can take it.
    func claimAnother(trace: VoiceMuxTransportStartupTrace) async throws -> VoiceMuxSSHClaimedRoot {
        try await pool.claimRoot(for: key, consumer: consumer, configuration: configuration, trace: trace)
    }

    private func markReleased() -> Bool {
        lock.withLock {
            guard !isReleased else { return false }
            isReleased = true
            return true
        }
    }
}

/// One authentication of an SSH root. The attempt records its own outcome as it finishes, so whoever holds it
/// can tell at once whether its result is in, before the pool's observer of the same attempt has run.
struct VoiceMuxSSHRootAttempt: Sendable {
    private enum Outcome: Sendable {
        case pending
        case authenticated(VoiceMuxSSHRoot)
        case failed
    }

    let task: Task<VoiceMuxSSHRoot, Error>
    private let outcome: NIOLockedValueBox<Outcome>

    init(authenticate: @escaping @Sendable () async throws -> VoiceMuxSSHRoot) {
        let outcome = NIOLockedValueBox(Outcome.pending)
        self.outcome = outcome
        task = Task.detached(priority: .userInitiated) {
            do {
                let root = try await authenticate()
                outcome.withLockedValue { $0 = .authenticated(root) }
                return root
            } catch {
                outcome.withLockedValue { $0 = .failed }
                throw error
            }
        }
    }

    var isFinished: Bool {
        outcome.withLockedValue { outcome in
            if case .pending = outcome { return false }
            return true
        }
    }

    /// Whether the attempt can no longer serve anyone: it failed, or the root it made has closed since.
    var isSpent: Bool {
        outcome.withLockedValue { outcome in
            switch outcome {
            case .pending:
                return false
            case .failed:
                return true
            case .authenticated(let root):
                return !root.rootChannel.isActive
            }
        }
    }
}

struct VoiceMuxSSHPreparedRoot {
    let trace: VoiceMuxTransportStartupTrace
    private let ownership: VoiceMuxSSHPreparedRootOwnership
    private let cancelAuthenticationOnClose: Bool
    private let attempt: VoiceMuxSSHRootAttempt

    fileprivate static func pooled(
        trace: VoiceMuxTransportStartupTrace,
        pool: VoiceMuxSSHRootService,
        key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID,
        configuration: VoiceMuxSSHRootConfiguration,
        attempt: VoiceMuxSSHRootAttempt
    ) -> VoiceMuxSSHPreparedRoot {
        VoiceMuxSSHPreparedRoot(
            trace: trace,
            ownership: .pooled(
                pool: pool,
                key: key,
                generation: generation,
                reservationID: reservationID,
                configuration: configuration
            ),
            cancelAuthenticationOnClose: false,
            attempt: attempt
        )
    }

    static func dedicated(
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> VoiceMuxSSHPreparedRoot {
        VoiceMuxSSHPreparedRoot(
            trace: trace,
            ownership: .dedicated,
            cancelAuthenticationOnClose: true,
            attempt: authenticationAttempt(configuration: configuration, trace: trace)
        )
    }

    /// Whether the root's authentication had its result when this was read.
    var isFinished: Bool {
        attempt.isFinished
    }

    func sshRoot() async throws -> VoiceMuxSSHRoot {
        try await attempt.task.value
    }

    func claim(
        _ sshRoot: VoiceMuxSSHRoot,
        consumer: VoiceMuxSSHRootConsumer = .other,
        trace: VoiceMuxTransportStartupTrace
    ) async throws -> VoiceMuxSSHClaimedRoot {
        switch ownership {
        case .dedicated:
            return VoiceMuxSSHClaimedRoot(
                sshRoot: sshRoot,
                lease: nil
            )

        case .pooled(let pool, let key, let generation, let reservationID, let configuration):
            let lease = try await trace.stage("sshRoot.pool.lease") {
                try await pool.leaseConnection(
                    sshRoot,
                    for: key,
                    generation: generation,
                    reservationID: reservationID,
                    configuration: configuration,
                    consumer: consumer
                )
            }
            return VoiceMuxSSHClaimedRoot(
                sshRoot: sshRoot,
                lease: lease
            )
        }
    }

    func cancelAndCleanup() async {
        switch ownership {
        case .pooled(let pool, let key, let generation, let reservationID, _):
            await pool.releaseReservation(
                for: key,
                generation: generation,
                reservationID: reservationID
            )
            return

        case .dedicated:
            break
        }

        guard cancelAuthenticationOnClose else { return }

        attempt.task.cancel()
        do {
            let sshRoot = try await attempt.task.value
            await sshRoot.close()
        } catch is CancellationError {
            GhosttyRuntimeTrace.latency("transport.prepare.cleanup cancelled")
        } catch {
            VoiceMuxLog.warning(.ssh, "root.preparedCleanupFailed", error: error)
        }
    }
}

private enum VoiceMuxSSHPreparedRootOwnership {
    case dedicated
    case pooled(
        pool: VoiceMuxSSHRootService,
        key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID,
        configuration: VoiceMuxSSHRootConfiguration
    )
}

/// A consumer's place on a server connection. Opening a session can move it, once, to another of the pool's
/// connections to the same server (see `openSession`), so `sshRoot` is whichever connection it holds now.
final class VoiceMuxSSHClaimedRoot: @unchecked Sendable {
    private let lock = NIOLock()
    private var root: VoiceMuxSSHRoot
    private var lease: VoiceMuxSSHRootLease?
    private var isReleased = false

    fileprivate init(
        sshRoot: VoiceMuxSSHRoot,
        lease: VoiceMuxSSHRootLease?
    ) {
        self.root = sshRoot
        self.lease = lease
    }

    var sshRoot: VoiceMuxSSHRoot {
        lock.withLock { root }
    }

    func releaseAfterFailedStart() async {
        await release(.invalidated)
    }

    func release(_ disposition: VoiceMuxSSHRootLeaseDisposition) async {
        let (root, lease) = lock.withLock { () -> (VoiceMuxSSHRoot, VoiceMuxSSHRootLease?) in
            isReleased = true
            return (self.root, self.lease)
        }
        if let lease {
            await lease.release(disposition)
        } else {
            await root.close()
        }
    }

    /// With `readsOnDemand`, the channel delivers data only after `read()` (see `VoiceMuxSSHRoot.openSessionChannel`).
    func openSessionChannel(
        trace: VoiceMuxTransportStartupTrace,
        readsOnDemand: Bool = false
    ) async throws -> Channel {
        try await openSession(trace: trace) { root in
            try await root.openSessionChannel(trace: trace, readsOnDemand: readsOnDemand)
        }
    }

    /// Moves after refusals within one open: enough for a burst of consumers to spread over the connections they
    /// need, while a server that keeps refusing can't make the app sign in again and again.
    private static let maximumMovesAfterRefusal = 4

    /// Runs `open`, which starts something that takes one of the server's sessions on this connection (an exec
    /// channel, a subsystem such as SFTP). When a connection that holds other sessions refuses it, the place moves to
    /// another pooled connection to the same server and `open` runs there; when the connection goes away during the
    /// open, the place moves once to a fresh one. A refused place always goes back as refused, so the full connection
    /// stays in the pool with its sessions, whatever the consumer does with the error. A refusal on a connection with
    /// nothing else on it means the server refuses sessions outright, and a dedicated connection has nowhere to move:
    /// their failures stand.
    func openSession<Value: Sendable>(
        trace: VoiceMuxTransportStartupTrace,
        _ open: @escaping @Sendable (VoiceMuxSSHRoot) async throws -> Value
    ) async throws -> Value {
        var movesAfterRefusal = 0
        var movedAfterLoss = false
        while true {
            let root = sshRoot
            do {
                return try await open(root)
            } catch {
                switch VoiceMuxSSHSessionOpenFailure(error, on: root) {
                case .refused?:
                    let mayMove = movesAfterRefusal < Self.maximumMovesAfterRefusal
                    guard try await moveAfterRefusal(mayMove: mayMove, trace: trace) else { throw error }
                    movesAfterRefusal += 1
                case .connectionLost?:
                    guard !movedAfterLoss, try await moveAfterLoss(trace: trace) else { throw error }
                    movedAfterLoss = true
                case nil:
                    throw error
                }
            }
        }
    }

    private func moveAfterRefusal(mayMove: Bool, trace: VoiceMuxTransportStartupTrace) async throws -> Bool {
        guard let lease = currentLease() else { return false }
        let othersOnConnection = await lease.releaseAfterRefusal()
        guard mayMove, othersOnConnection else { return false }
        return try await move(from: lease, reason: "refused", trace: trace)
    }

    private func moveAfterLoss(trace: VoiceMuxTransportStartupTrace) async throws -> Bool {
        guard let lease = currentLease() else { return false }
        await lease.release(.invalidated)
        return try await move(from: lease, reason: "connectionLost", trace: trace)
    }

    /// The lease to move from, unless this place has none (a dedicated connection) or was given back.
    private func currentLease() -> VoiceMuxSSHRootLease? {
        lock.withLock { isReleased ? nil : lease }
    }

    private func move(
        from lease: VoiceMuxSSHRootLease,
        reason: String,
        trace: VoiceMuxTransportStartupTrace
    ) async throws -> Bool {
        trace.event("sshRoot.pool.move", fields: ["reason": reason])
        let next = try await lease.claimAnother(trace: trace)
        let (nextRoot, nextLease) = next.handOver()
        let stillWanted = lock.withLock { () -> Bool in
            guard !isReleased else { return false }
            root = nextRoot
            self.lease = nextLease
            return true
        }
        guard stillWanted else {
            // Released while moving: the new place is given straight back.
            await next.release(.reusable)
            throw CancellationError()
        }
        return true
    }

    /// The connection and lease, for another claimed root to take over; this one is not used afterwards.
    private func handOver() -> (VoiceMuxSSHRoot, VoiceMuxSSHRootLease?) {
        lock.withLock { (root, lease) }
    }
}

actor VoiceMuxSSHRootService {
    /// The reason the connection check runs with after a usable network path change.
    static let networkCheckReason = "network"

    nonisolated let tailscaleSSHCheckChallengeBroker = TailscaleSSHCheckChallengeBroker()

    /// One pooled connection. A server usually has one per purpose; another is signed in only when the server
    /// refuses a session on every connection it has (see `isRefusingSessions`).
    private struct Entry {
        let key: VoiceMuxSSHRootKey
        let generation: UUID
        let attempt: VoiceMuxSSHRootAttempt
        var activeLeaseCount: Int
        var reservationIDs: Set<UUID>
        var idleCloseTask: Task<Void, Never>?
        var readiness: VoiceMuxSSHRootReadiness
        /// The server refused a session on this connection while it held its current leases (OpenSSH limits the
        /// sessions per connection). New consumers go to another connection until one of these leases is given back.
        var isRefusingSessions = false
    }

    /// A root removed from the pool while sessions still lease it: no
    /// new leases, and the underlying connection closes only when the
    /// last lease releases. Closing immediately on invalidation would
    /// let one session's channel-level failure kill healthy sibling
    /// sessions sharing the root; a genuinely dead root drains fast
    /// because every sibling errors out and releases.
    private struct RetiredEntry {
        let task: Task<VoiceMuxSSHRoot, Error>
        var activeLeaseCount: Int
    }

    private struct EntrySnapshot: Sendable {
        let generation: UUID
        let attempt: VoiceMuxSSHRootAttempt
        let didReuse: Bool
        let readiness: VoiceMuxSSHRootReadiness
    }

    private enum LeaseEntryResult: Equatable {
        case leased
        case busy
        case stale(closeConnection: Bool)
    }

    private enum ReleaseEntryResult {
        /// Lease returned; the connection stays open.
        case retained
        /// Caller owns closing the connection (last lease of a retired
        /// root, or a root the pool no longer tracks).
        case close
    }

    private let idleTimeout: Duration
    /// Pooled connections by generation, and each key's generations in the order consumers try them: SSH
    /// multiplexes every consumer's channels over one connection, so a key gets another only when the server
    /// refuses sessions on the ones it has.
    private var entries: [UUID: Entry] = [:]
    private var generationsByKey: [VoiceMuxSSHRootKey: [UUID]] = [:]
    private var retiredEntries: [UUID: RetiredEntry] = [:]

    /// Servers a prewarm couldn't reach, left alone for a while (`VoiceMuxPrewarmBackoff`).
    private var prewarmBackoff = VoiceMuxPrewarmBackoff<VoiceMuxSSHRootKey>()
    private let now: @Sendable () -> ContinuousClock.Instant

    init(idleTimeout: Duration = .seconds(120), now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.idleTimeout = idleTimeout
        self.now = now
    }

    func snapshot() -> VoiceMuxSSHRootServiceSnapshot {
        VoiceMuxSSHRootServiceSnapshot(
            retiredCount: retiredEntries.count,
            entries: generationsByKey.mapValues { generations in
                generations.compactMap { entries[$0] }.map { entry in
                    VoiceMuxSSHRootServiceSnapshot.Entry(
                        generation: entry.generation,
                        readiness: entry.readiness,
                        activeLeaseCount: entry.activeLeaseCount,
                        reservationCount: entry.reservationIDs.count,
                        isIdleCloseScheduled: entry.idleCloseTask != nil,
                        isRefusingSessions: entry.isRefusingSessions
                    )
                }
            }
        )
    }

    /// Checks that each connection still answers (`VoiceMuxSSHRoot.checkAlive`), all at once; run when the app comes
    /// back to the foreground and when the network path changes, the moments a connection most often dies without
    /// a word. A dead one is closed, so its sessions fail and reconnect now.
    func checkConnections(reason: String) {
        let ready = entries.values.filter { $0.readiness == .ready }.map(\.attempt.task)
        let tasks = ready + retiredEntries.values.map(\.task)
        GhosttyRuntimeTrace.latency("sshRoot.pool.check reason=\(reason) roots=\(tasks.count)")
        for task in tasks {
            Task.detached(priority: .userInitiated) {
                guard let root = try? await task.value else { return }
                await root.checkAlive(reason: reason)
            }
        }
    }

    func prewarmConnection(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace,
        reason: String
    ) {
        // A connection already in the pool is used whatever happened to an earlier prewarm.
        let isPooled = generationsByKey[key]?.isEmpty == false
        guard isPooled || prewarmBackoff.allows(key, at: now()) else {
            trace.event("sshRoot.prewarm.backedOff", fields: poolTraceFields(key: key, reason: reason, readiness: .connecting))
            return
        }
        let snapshot = entrySnapshot(
            for: key,
            configuration: configuration,
            trace: trace
        )
        let eventPrefix = snapshot.didReuse ? "sshRoot.prewarm.hit" : "sshRoot.prewarm.miss"
        trace.event(
            eventPrefix,
            fields: poolTraceFields(key: key, reason: reason, readiness: snapshot.readiness)
        )

        guard snapshot.readiness == .connecting else { return }

        Task {
            do {
                _ = try await snapshot.attempt.task.value
                prewarmBackoff.succeeded(key)
                trace.event(
                    "sshRoot.prewarm.ready",
                    fields: poolTraceFields(key: key, reason: reason, readiness: .ready)
                )
            } catch is CancellationError {
                trace.event(
                    "sshRoot.prewarm.cancelled",
                    fields: poolTraceFields(key: key, reason: reason, readiness: .connecting)
                )
            } catch {
                var fields = poolTraceFields(key: key, reason: reason, readiness: .connecting)
                fields["error"] = VoiceMuxLogger.errorLabel(error)
                trace.event("sshRoot.prewarm.failed", fields: fields)
                let wait = prewarmBackoff.failed(key, at: now())
                VoiceMuxLog.warning(.ssh, "root.prewarmFailed", [
                    "server_id": key.serverID.uuidString, "port": key.port, "reason": reason,
                    "next_prewarm_s": Int(wait / .seconds(1)),
                ], error: error)
            }
        }
    }

    func preparedRoot(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> VoiceMuxSSHPreparedRoot {
        let (snapshot, reservationID) = reserveEntry(
            for: key,
            configuration: configuration,
            trace: trace
        )
        trace.event(
            snapshot.didReuse ? "sshRoot.pool.hit" : "sshRoot.pool.miss",
            fields: poolTraceFields(key: key, readiness: snapshot.readiness)
        )

        return VoiceMuxSSHPreparedRoot.pooled(
            trace: trace,
            pool: self,
            key: key,
            generation: snapshot.generation,
            reservationID: reservationID,
            configuration: configuration,
            attempt: snapshot.attempt
        )
    }

    /// Claims a place on a pooled connection for `key`, authenticating one first when the pool has none that can
    /// take it. A claim that fails gives back what it reserved.
    nonisolated func claimRoot(
        for key: VoiceMuxSSHRootKey,
        consumer: VoiceMuxSSHRootConsumer = .other,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) async throws -> VoiceMuxSSHClaimedRoot {
        let preparedRoot = await preparedRoot(for: key, configuration: configuration, trace: trace)
        do {
            let sshRoot = try await trace.stage("sshRoot.ready") {
                try await preparedRoot.sshRoot()
            }
            return try await preparedRoot.claim(sshRoot, consumer: consumer, trace: trace)
        } catch {
            await preparedRoot.cancelAndCleanup()
            throw error
        }
    }

    fileprivate func leaseConnection(
        _ connection: VoiceMuxSSHRoot,
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID,
        configuration: VoiceMuxSSHRootConfiguration,
        consumer: VoiceMuxSSHRootConsumer
    ) async throws -> VoiceMuxSSHRootLease {
        switch leaseEntry(for: key, generation: generation, reservationID: reservationID) {
        case .leased:
            connection.notePoolLeases(leaseCount(generation))
            logLease("root.leased", key: key, generation: generation, consumer: consumer)
        case .stale(let closeConnection):
            if closeConnection {
                await connection.close()
            }
            throw VoiceMuxSSHRootServiceError.stalePreparedRoot
        case .busy:
            throw VoiceMuxSSHRootServiceError.closed
        }

        return VoiceMuxSSHRootLease(
            connection: connection,
            pool: self,
            key: key,
            generation: generation,
            configuration: configuration,
            consumer: consumer
        )
    }

    fileprivate func releaseConnection(
        _ connection: VoiceMuxSSHRoot,
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        disposition: VoiceMuxSSHRootLeaseDisposition,
        consumer: VoiceMuxSSHRootConsumer
    ) async {
        let result = releaseEntry(for: key, generation: generation, disposition: disposition)
        connection.notePoolLeases(leaseCount(generation))
        logLease("root.released", key: key, generation: generation, consumer: consumer)
        switch result {
        case .retained:
            break
        case .close:
            await connection.close()
        }
    }

    fileprivate func releaseConnectionAfterRefusal(
        _ connection: VoiceMuxSSHRoot,
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        consumer: VoiceMuxSSHRootConsumer
    ) async -> Bool {
        let (result, othersRemain) = releaseEntryAfterRefusal(for: key, generation: generation)
        connection.notePoolLeases(leaseCount(generation))
        logLease("root.released", key: key, generation: generation, consumer: consumer)
        if result == .close {
            await connection.close()
        }
        return othersRemain
    }

    /// A lease taken or given back, with what holds it and how many the connection has left: an exported log then
    /// names whatever keeps a quiet connection open (and its keepalive probing). No host or user.
    private func logLease(
        _ event: StaticString, key: VoiceMuxSSHRootKey, generation: UUID, consumer: VoiceMuxSSHRootConsumer
    ) {
        VoiceMuxLog.debug(.ssh, event, [
            "consumer": consumer.rawValue, "purpose": key.purpose.rawValue, "leases": leaseCount(generation),
            "pooled": entries[generation] != nil,
        ])
    }

    /// The leases on the connection, pooled or retired; none once the pool has let it go.
    private func leaseCount(_ generation: UUID) -> Int {
        entries[generation]?.activeLeaseCount ?? retiredEntries[generation]?.activeLeaseCount ?? 0
    }

    @discardableResult
    private func leaseEntry(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID
    ) -> LeaseEntryResult {
        guard var entry = entries[generation] else {
            return .stale(closeConnection: retiredEntries[generation] == nil)
        }
        guard entry.reservationIDs.contains(reservationID) else {
            return .busy
        }

        entry.idleCloseTask?.cancel()
        entry.idleCloseTask = nil
        entry.reservationIDs.remove(reservationID)
        entry.activeLeaseCount += 1
        entries[generation] = entry
        return .leased
    }

    @discardableResult
    private func releaseEntry(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        disposition: VoiceMuxSSHRootLeaseDisposition
    ) -> ReleaseEntryResult {
        guard var entry = entries[generation] else {
            return releaseUnpooledLease(generation: generation)
        }

        switch disposition {
        case .reusable:
            entry.activeLeaseCount = max(0, entry.activeLeaseCount - 1)
            // A session given back frees a place the server refused before.
            entry.isRefusingSessions = false
            entries[generation] = entry
            scheduleIdleCloseIfNeeded(for: key, generation: generation)
            return .retained

        case .invalidated:
            entry.idleCloseTask?.cancel()
            removeEntry(generation)
            let remaining = max(0, entry.activeLeaseCount - 1)
            guard remaining > 0 else {
                return .close
            }
            retiredEntries[generation] = RetiredEntry(
                task: entry.attempt.task,
                activeLeaseCount: remaining
            )
            return .retained
        }
    }

    /// The refused consumer's lease goes back, and the connection takes no new consumers while the leases that
    /// filled it remain. Also says whether any remain.
    private func releaseEntryAfterRefusal(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) -> (ReleaseEntryResult, othersRemain: Bool) {
        guard var entry = entries[generation] else {
            let othersRemain = (retiredEntries[generation]?.activeLeaseCount ?? 0) > 1
            return (releaseUnpooledLease(generation: generation), othersRemain)
        }

        entry.activeLeaseCount = max(0, entry.activeLeaseCount - 1)
        entry.isRefusingSessions = entry.activeLeaseCount > 0
        entries[generation] = entry
        scheduleIdleCloseIfNeeded(for: key, generation: generation)
        return (.retained, entry.activeLeaseCount > 0)
    }

    /// A lease on a connection that has left the pool: a retired one closes with its last lease; one the pool
    /// no longer knows is the caller's to close.
    private func releaseUnpooledLease(generation: UUID) -> ReleaseEntryResult {
        guard var retired = retiredEntries[generation] else {
            return .close
        }
        retired.activeLeaseCount = max(0, retired.activeLeaseCount - 1)
        if retired.activeLeaseCount == 0 {
            retiredEntries.removeValue(forKey: generation)
            return .close
        }
        retiredEntries[generation] = retired
        return .retained
    }

    func releaseReservation(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID
    ) {
        guard var entry = entries[generation],
              entry.reservationIDs.contains(reservationID) else {
            return
        }

        entry.reservationIDs.remove(reservationID)
        entries[generation] = entry
        scheduleIdleCloseIfNeeded(for: key, generation: generation)
    }

    func closeIdleConnections(forServerID serverID: SavedServer.ID) {
        let closing = entries.values.filter { entry in
            entry.key.serverID == serverID
                && entry.activeLeaseCount == 0
                && entry.reservationIDs.isEmpty
        }

        for entry in closing {
            entry.idleCloseTask?.cancel()
            removeEntry(entry.generation)
            closeEntryTask(entry.attempt.task, reason: "server_profile_changed")
        }
    }

    /// The key's connection for a prewarm: the first there is, or a new one signing in.
    private func entrySnapshot(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> EntrySnapshot {
        removeSpentEntries(for: key)
        if let existing = orderedEntries(for: key).first {
            return EntrySnapshot(
                generation: existing.generation,
                attempt: existing.attempt,
                didReuse: true,
                readiness: existing.readiness
            )
        }

        let entry = addEntry(for: key, configuration: configuration, trace: trace, reservationID: nil)
        return EntrySnapshot(
            generation: entry.generation,
            attempt: entry.attempt,
            didReuse: false,
            readiness: .connecting
        )
    }

    /// A place on the key's first connection that takes new consumers, or on a new one signing in when none does.
    private func reserveEntry(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> (EntrySnapshot, UUID) {
        let reservationID = UUID()
        removeSpentEntries(for: key)
        if let snapshot = reserveExistingEntry(for: key, reservationID: reservationID) {
            return (snapshot, reservationID)
        }

        let entry = addEntry(for: key, configuration: configuration, trace: trace, reservationID: reservationID)
        return (
            EntrySnapshot(
                generation: entry.generation,
                attempt: entry.attempt,
                didReuse: false,
                readiness: .connecting
            ),
            reservationID
        )
    }

    private func reserveExistingEntry(
        for key: VoiceMuxSSHRootKey,
        reservationID: UUID
    ) -> EntrySnapshot? {
        guard var existing = orderedEntries(for: key).first(where: { !$0.isRefusingSessions }) else {
            return nil
        }

        existing.idleCloseTask?.cancel()
        existing.idleCloseTask = nil
        existing.reservationIDs.insert(reservationID)
        entries[existing.generation] = existing
        return EntrySnapshot(
            generation: existing.generation,
            attempt: existing.attempt,
            didReuse: true,
            readiness: existing.readiness
        )
    }

    private func addEntry(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace,
        reservationID: UUID?
    ) -> Entry {
        let entry = Entry(
            key: key,
            generation: UUID(),
            attempt: makeAuthenticationAttempt(configuration: configuration, trace: trace),
            activeLeaseCount: 0,
            reservationIDs: reservationID.map { [$0] } ?? [],
            idleCloseTask: nil,
            readiness: .connecting
        )
        insertEntry(entry)
        observeAuthenticationResult(entry.attempt.task, for: key, generation: entry.generation)
        return entry
    }

    private func insertEntry(_ entry: Entry) {
        entries[entry.generation] = entry
        generationsByKey[entry.key, default: []].append(entry.generation)
    }

    private func removeEntry(_ generation: UUID) {
        guard let entry = entries.removeValue(forKey: generation) else { return }
        generationsByKey[entry.key]?.removeAll { $0 == generation }
        if generationsByKey[entry.key]?.isEmpty == true {
            generationsByKey.removeValue(forKey: entry.key)
        }
    }

    private func orderedEntries(for key: VoiceMuxSSHRootKey) -> [Entry] {
        (generationsByKey[key] ?? []).compactMap { entries[$0] }
    }

    private nonisolated func makeAuthenticationAttempt(
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> VoiceMuxSSHRootAttempt {
        VoiceMuxSSHPreparedRoot.authenticationAttempt(configuration: configuration, trace: trace)
    }

    /// An entry whose attempt failed or whose root has closed is never handed to anyone: it goes before a
    /// lookup, even when the observer that removes it has not run yet. Its leases drain as a retired root.
    private func removeSpentEntries(for key: VoiceMuxSSHRootKey) {
        for entry in orderedEntries(for: key) where entry.attempt.isSpent {
            rootChannelClosed(for: key, generation: entry.generation)
        }
    }

    private func observeAuthenticationResult(
        _ task: Task<VoiceMuxSSHRoot, Error>,
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        Task {
            do {
                let root = try await task.value
                self.authenticationSucceeded(for: key, generation: generation)
                root.rootChannel.closeFuture.whenComplete { _ in
                    Task {
                        await self.rootChannelClosed(for: key, generation: generation)
                    }
                }
            } catch {
                self.authenticationFailed(for: key, generation: generation)
            }
        }
    }

    private func authenticationSucceeded(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        guard var entry = entries[generation] else { return }
        entry.readiness = .ready
        entries[generation] = entry
        scheduleIdleCloseIfNeeded(for: key, generation: generation)
    }

    private func authenticationFailed(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        guard let entry = entries[generation] else { return }
        entry.idleCloseTask?.cancel()
        removeEntry(generation)
    }

    private func rootChannelClosed(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        guard let entry = entries[generation] else { return }
        entry.idleCloseTask?.cancel()
        removeEntry(generation)

        guard entry.activeLeaseCount > 0 else { return }
        retiredEntries[generation] = RetiredEntry(
            task: entry.attempt.task,
            activeLeaseCount: entry.activeLeaseCount
        )
    }

    private func scheduleIdleCloseIfNeeded(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        guard var entry = entries[generation] else { return }
        guard entry.activeLeaseCount == 0, entry.reservationIDs.isEmpty else { return }

        entry.idleCloseTask?.cancel()
        entry.idleCloseTask = Task {
            do {
                try await Task.sleep(for: idleTimeout)
                self.closeIdleEntry(for: key, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                VoiceMuxLog.closeFailed(.ssh, "root.idleCloseFailed", error: error)
            }
        }
        entries[generation] = entry
    }

    private func closeIdleEntry(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        guard let entry = entries[generation] else { return }
        guard entry.activeLeaseCount == 0, entry.reservationIDs.isEmpty else { return }

        entry.idleCloseTask?.cancel()
        removeEntry(generation)
        closeEntryTask(entry.attempt.task, reason: "idle_timeout")
    }

#if DEBUG
    func closeAllConnectionsForTesting() {
        let closing = Array(entries.values)
        entries.removeAll()
        generationsByKey.removeAll()

        for entry in closing {
            entry.idleCloseTask?.cancel()
            closeEntryTask(entry.attempt.task, reason: "testing_cleanup")
        }

        let retired = Array(retiredEntries.values)
        retiredEntries.removeAll()
        for entry in retired {
            closeEntryTask(entry.task, reason: "testing_cleanup")
        }
    }

    @discardableResult
    func insertEntryForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID = UUID(),
        readiness: VoiceMuxSSHRootReadiness = .ready,
        activeLeaseCount: Int = 0,
        reservationID: UUID? = nil,
        idleCloseScheduled: Bool = false,
        isRefusingSessions: Bool = false,
        alongsideExisting: Bool = false,
        attempt: VoiceMuxSSHRootAttempt? = nil
    ) -> UUID {
        if !alongsideExisting {
            for existing in orderedEntries(for: key) {
                existing.idleCloseTask?.cancel()
                removeEntry(existing.generation)
            }
        }
        var entry = Entry(
            key: key,
            generation: generation,
            // By default the entry's attempt stays in progress until the pool cancels it.
            attempt: attempt ?? VoiceMuxSSHRootAttempt {
                try await Task.sleep(for: .seconds(86_400))
                throw CancellationError()
            },
            activeLeaseCount: activeLeaseCount,
            reservationIDs: reservationID.map { [$0] } ?? [],
            idleCloseTask: idleCloseScheduled ? Self.testingIdleCloseTask() : nil,
            readiness: readiness
        )
        entry.isRefusingSessions = isRefusingSessions
        insertEntry(entry)
        return generation
    }

    /// Whether other leases remain on the connection after the refused one goes back.
    func releaseEntryAfterRefusalForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) -> Bool {
        releaseEntryAfterRefusal(for: key, generation: generation).othersRemain
    }

    /// The connection `preparedRoot` picks (an existing one taking consumers, or a new one signing in), and the
    /// key's connections at that moment, before a new one's sign-in can finish either way.
    func preparedGenerationForTesting(
        for key: VoiceMuxSSHRootKey,
        configuration: VoiceMuxSSHRootConfiguration
    ) -> (prepared: UUID, generations: [UUID]) {
        let (snapshot, _) = reserveEntry(
            for: key,
            configuration: configuration,
            trace: VoiceMuxTransportStartupTrace(flowID: nil)
        )
        return (snapshot.generation, orderedEntries(for: key).map(\.generation))
    }

    func leaseEntryForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID
    ) throws {
        guard leaseEntry(for: key, generation: generation, reservationID: reservationID) == .leased else {
            throw VoiceMuxSSHRootServiceError.closed
        }
    }

    func staleLeaseShouldCloseConnectionForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID
    ) -> Bool? {
        guard case .stale(let closeConnection) = leaseEntry(
            for: key,
            generation: generation,
            reservationID: reservationID
        ) else {
            return nil
        }
        return closeConnection
    }

    /// The connection a new consumer would get a place on, and the place, or nil when every connection is refusing.
    func reserveEntryForTesting(
        for key: VoiceMuxSSHRootKey
    ) -> (generation: UUID, reservationID: UUID)? {
        let reservationID = UUID()
        return reserveExistingEntry(for: key, reservationID: reservationID).map { ($0.generation, reservationID) }
    }

    func releaseReservationForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        reservationID: UUID
    ) {
        releaseReservation(
            for: key,
            generation: generation,
            reservationID: reservationID
        )
    }

    func releaseEntryForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID,
        disposition: VoiceMuxSSHRootLeaseDisposition
    ) {
        releaseEntry(
            for: key,
            generation: generation,
            disposition: disposition
        )
    }

    func markAuthenticationSucceededForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        authenticationSucceeded(for: key, generation: generation)
    }

    func markAuthenticationFailedForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        authenticationFailed(for: key, generation: generation)
    }

    func markRootChannelClosedForTesting(
        for key: VoiceMuxSSHRootKey,
        generation: UUID
    ) {
        rootChannelClosed(for: key, generation: generation)
    }

    private static func testingIdleCloseTask() -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
        }
    }
#endif

    private nonisolated func closeEntryTask(
        _ task: Task<VoiceMuxSSHRoot, Error>,
        reason: String
    ) {
        task.cancel()
        Task {
            do {
                let connection = try await task.value
                GhosttyRuntimeTrace.latency("sshRoot.pool.close reason=\(reason)")
                await connection.close()
            } catch is CancellationError {
                GhosttyRuntimeTrace.latency("sshRoot.pool.close cancelled reason=\(reason)")
            } catch {
                VoiceMuxLog.closeFailed(.ssh, "root.poolCloseFailed", ["reason": reason], error: error)
            }
        }
    }

    private func poolTraceFields(
        key: VoiceMuxSSHRootKey,
        reason: String? = nil,
        readiness: VoiceMuxSSHRootReadiness
    ) -> [String: String] {
        var fields = [
            "port": "\(key.port)",
            "readiness": readiness.traceValue,
            "serverID": key.serverID.uuidString,
        ]
        if let reason {
            fields["reason"] = reason
        }
        return fields
    }
}

private extension VoiceMuxSSHPreparedRoot {
    static func authenticationAttempt(
        configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) -> VoiceMuxSSHRootAttempt {
        VoiceMuxSSHRootAttempt {
            try await VoiceMuxSSHRootBootstrap.authenticate(
                using: configuration,
                trace: trace
            )
        }
    }
}

/// Registers the legacy `ssh-rsa` host-key algorithm (RSA with SHA-1
/// signatures) process-wide. This is enabled only after explicit user
/// opt-in for servers that offer no supported modern host-key algorithm.
/// VoiceMux's normal trusted-host verification still applies.
enum VoiceMuxSSHAlgorithmRegistration {
    private static let registerOnce: Void = {
        NIOSSHAlgorithms.register(
            publicKey: Insecure.RSA.PublicKey.self,
            signature: Insecure.RSA.Signature.self
        )
    }()

    static func ensureRegistered() {
        _ = registerOnce
    }
}

enum VoiceMuxSSHRootBootstrap {
    /// OpenSSH's channel packet size. swift-nio-ssh sizes each channel's receive window at 64
    /// packets, so this gives every channel the 2 MiB window OpenSSH
    /// uses, which also bounds what a channel that stops reading can queue on the phone.
    static let channelMaximumPacketSize = 32768

    static func authenticate(
        using configuration: VoiceMuxSSHRootConfiguration,
        trace: VoiceMuxTransportStartupTrace
    ) async throws -> VoiceMuxSSHRoot {
        var rootChannel: Channel?

        do {
            trace.event("bootstrap.configure.begin")
            let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connectTimeout(configuration.connectTimeout)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            trace.event("bootstrap.configure.end")

            let inboundActivity = VoiceMuxLastActivity()
            let marks = VoiceMuxSSHAuthenticationMarks()
            let connection = try await trace.stage(
                "tcpConnect",
                fields: [
                    "port": "\(configuration.port)",
                ]
            ) {
                try await bootstrap.connect(
                    host: configuration.host,
                    port: configuration.port,
                    channelInitializer: { channel in
                        channel.pipeline.addHandler(
                            VoiceMuxSSHInboundActivityHandler(activity: inboundActivity),
                            position: .first
                        ).flatMap {
                            configureChannel(channel, using: configuration, marks: marks)
                        }
                    }
                )
            }
            let channel = connection.channel
            rootChannel = channel

            let authenticationStart = GhosttyRuntimeTrace.nowNanos()
            try await trace.stage("sshAuthentication") {
                try await connection.authenticated.get()
            }
            // Where the sign-in's time went: the key exchange up to the server's host key, checking that key, and the
            // user authentication from its first offer. Timings only.
            VoiceMuxLog.log(.info, .ssh, "startup.authSplit", pairs: marks.fields(from: authenticationStart))

            // Bound to the channel's event loop, where the handler lives, so it never leaves it.
            let sshHandler = try await trace.stage("sshHandler.lookup") {
                try await channel.eventLoop.submit {
                    NIOLoopBound(
                        try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self),
                        eventLoop: channel.eventLoop
                    )
                }.get()
            }

            let root = VoiceMuxSSHRoot(
                rootChannel: channel,
                childChannelOpener: VoiceMuxSSHChildChannelOpener(sshHandler: sshHandler),
                inboundActivity: inboundActivity
            )
            root.startKeepalive(clock: ContinuousClock())
            return root
        } catch {
            if let rootChannel {
                try? await rootChannel.close()
            }
            throw error
        }
    }

    /// Retain each attempt's authentication result before the channel can close and remove its handlers.
    /// Authentication is awaited after connect: waiting here would prevent socket registration.
    static func configureChannel(
        _ channel: Channel,
        using configuration: VoiceMuxSSHRootConfiguration,
        marks: VoiceMuxSSHAuthenticationMarks = VoiceMuxSSHAuthenticationMarks()
    ) -> EventLoopFuture<(channel: Channel, authenticated: EventLoopFuture<Void>)> {
        let handshake = VoiceMuxSSHRootHandshakeHandler(
            eventLoop: channel.eventLoop,
            timeout: configuration.authenticationTimeout,
            onTailscaleSSHCheck: configuration.onTailscaleSSHCheck
        )
        let authenticationMethod: SSHAuthenticationMethod
        do {
            authenticationMethod = try configuration.authenticationMethod()
        } catch {
            return channel.eventLoop.makeFailedFuture(error)
        }

        var sshConfiguration = SSHClientConfiguration(
            userAuthDelegate: VoiceMuxSSHAuthenticationMarks.UserAuth(inner: authenticationMethod, marks: marks),
            serverAuthDelegate: VoiceMuxSSHAuthenticationMarks.ServerAuth(inner: configuration.hostKeyValidator, marks: marks)
        )
        sshConfiguration.maximumPacketSize = channelMaximumPacketSize
        let sshHandler = NIOSSHHandler(
            role: .client(sshConfiguration),
            allocator: channel.allocator,
            inboundChildChannelInitializer: { channel, _ in
                channel.eventLoop.makeFailedFuture(
                    VoiceMuxSSHRootServiceError.unsupportedInboundChannel
                )
            }
        )

        let authenticated = handshake.authenticated
        // On the channel's event loop, as its initializer runs, so the handlers are added in place.
        do {
            try channel.pipeline.syncOperations.addHandler(sshHandler)
            try channel.pipeline.syncOperations.addHandler(handshake)
        } catch {
            return channel.eventLoop.makeFailedFuture(error)
        }
        return channel.eventLoop.makeSucceededFuture((channel: channel, authenticated: authenticated))
    }
}

final class VoiceMuxSSHRootHandshakeHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = Any

    private struct Disconnected: Error {}

    private struct State {
        var isComplete = false
        var challenge: TailscaleSSHCheckChallenge?
    }

    private enum Completion {
        case success
        case failure(any Error)
        case timeout(TimeAmount)
    }

    private let promise: EventLoopPromise<Void>
    private let state: NIOLockedValueBox<State>
    private let requestID: TailscaleSSHCheckRequest.ID
    private let onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)?

    var authenticated: EventLoopFuture<Void> {
        promise.futureResult
    }

    init(
        eventLoop: EventLoop,
        timeout: TimeAmount,
        onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)? = nil
    ) {
        let promise = eventLoop.makePromise(of: Void.self)
        let state = NIOLockedValueBox(State())
        let requestID = UUID()

        self.promise = promise
        self.state = state
        self.requestID = requestID
        self.onTailscaleSSHCheck = onTailscaleSSHCheck

        let timeoutTask = eventLoop.scheduleTask(in: timeout) {
            Self.complete(
                .timeout(timeout),
                promise: promise,
                state: state,
                requestID: requestID,
                onTailscaleSSHCheck: onTailscaleSSHCheck
            )
        }
        promise.futureResult.whenComplete { _ in
            timeoutTask.cancel()
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            complete(.success)
        } else if let banner = event as? NIOUserAuthBannerEvent,
                  let challenge = TailscaleSSHCheckChallenge.parse(from: banner.message) {
            let eventLoop = context.eventLoop
            let request = state.withLockedValue { state -> TailscaleSSHCheckRequest? in
                guard !state.isComplete, state.challenge != challenge else { return nil }
                state.challenge = challenge
                return TailscaleSSHCheckRequest(
                    id: requestID,
                    challenge: challenge,
                    cancel: { [weak self] in
                        guard let self else { return }
                        eventLoop.execute { self.complete(.failure(CancellationError())) }
                    }
                )
            }
            if let request, let onTailscaleSSHCheck {
                onTailscaleSSHCheck(.presented(request))
            }
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        complete(.failure(error))
        context.fireErrorCaught(error)
        // NIOSSH reports a failed key exchange here and leaves the connection open, so channel
        // messages held for that exchange would wait forever unless the connection closes.
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        complete(.failure(Disconnected()))
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        complete(.failure(Disconnected()))
    }

    deinit {
        complete(.failure(Disconnected()))
    }

    private func complete(_ completion: Completion) {
        Self.complete(
            completion,
            promise: promise,
            state: state,
            requestID: requestID,
            onTailscaleSSHCheck: onTailscaleSSHCheck
        )
    }

    private static func complete(
        _ completion: Completion,
        promise: EventLoopPromise<Void>,
        state: NIOLockedValueBox<State>,
        requestID: TailscaleSSHCheckRequest.ID,
        onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)?
    ) {
        let hadChallenge = state.withLockedValue { state -> Bool? in
            guard !state.isComplete else { return nil }
            state.isComplete = true
            let hadChallenge = state.challenge != nil
            state.challenge = nil
            return hadChallenge
        }
        guard let hadChallenge else { return }

        if hadChallenge {
            onTailscaleSSHCheck?(.finished(requestID))
        }

        switch completion {
        case .success:
            promise.succeed(())
        case .failure(let error):
            promise.fail(error)
        case .timeout(let timeout):
            if hadChallenge {
                promise.fail(TailscaleSSHCheckError.verificationTimedOut)
            } else {
                promise.fail(ChannelError.connectTimeout(timeout))
            }
        }
    }
}

/// When a connection's sign-in reached its steps, for the log (`startup.authSplit`): the server's host key arriving
/// (the key exchange's end), that key checked, and the first user authentication offer asked for.
final class VoiceMuxSSHAuthenticationMarks: Sendable {
    private struct Times {
        var hostKeyAt: UInt64?
        var hostKeyCheckedAt: UInt64?
        var firstOfferAt: UInt64?
        var offers = 0
    }

    private let times = NIOLockedValueBox(Times())

    func hostKeyArrived(at time: UInt64 = GhosttyRuntimeTrace.nowNanos()) {
        times.withLockedValue { if $0.hostKeyAt == nil { $0.hostKeyAt = time } }
    }

    func hostKeyChecked(at time: UInt64 = GhosttyRuntimeTrace.nowNanos()) {
        times.withLockedValue { if $0.hostKeyCheckedAt == nil { $0.hostKeyCheckedAt = time } }
    }

    func offerAsked(at time: UInt64 = GhosttyRuntimeTrace.nowNanos()) {
        times.withLockedValue {
            if $0.firstOfferAt == nil { $0.firstOfferAt = time }
            $0.offers += 1
        }
    }

    /// The steps' durations from `start` (the sign-in's start, just after the TCP connect) to `end`: `kex_ms` to the
    /// host key, `hostkey_ms` checking it, `userauth_ms` from the first offer, and how many offers were asked for.
    /// A step that didn't happen is left out.
    func fields(from start: UInt64, to end: UInt64 = GhosttyRuntimeTrace.nowNanos()) -> [(String, String)] {
        let times = times.withLockedValue { $0 }
        var fields: [(String, String)] = []
        if let hostKeyAt = times.hostKeyAt {
            fields.append(("kex_ms", GhosttyRuntimeTrace.elapsedMilliseconds(from: start, to: hostKeyAt)))
            if let checked = times.hostKeyCheckedAt {
                fields.append(("hostkey_ms", GhosttyRuntimeTrace.elapsedMilliseconds(from: hostKeyAt, to: checked)))
            }
        }
        if let firstOfferAt = times.firstOfferAt {
            fields.append(("userauth_ms", GhosttyRuntimeTrace.elapsedMilliseconds(from: firstOfferAt, to: end)))
        }
        fields.append(("offers", "\(times.offers)"))
        return fields
    }

    /// Passes the server's host key on to `inner`, marking when it came and when the check ended.
    struct ServerAuth: NIOSSHClientServerAuthenticationDelegate {
        let inner: NIOSSHClientServerAuthenticationDelegate
        let marks: VoiceMuxSSHAuthenticationMarks

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            marks.hostKeyArrived()
            let marks = marks
            validationCompletePromise.futureResult.whenComplete { _ in marks.hostKeyChecked() }
            inner.validateHostKey(hostKey: hostKey, validationCompletePromise: validationCompletePromise)
        }
    }

    /// Passes each user authentication request on to `inner`, marking the first.
    struct UserAuth: NIOSSHClientUserAuthenticationDelegate {
        let inner: NIOSSHClientUserAuthenticationDelegate
        let marks: VoiceMuxSSHAuthenticationMarks

        func nextAuthenticationType(
            availableMethods: NIOSSHAvailableUserAuthenticationMethods,
            nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
        ) {
            marks.offerAsked()
            inner.nextAuthenticationType(availableMethods: availableMethods, nextChallengePromise: nextChallengePromise)
        }
    }
}
