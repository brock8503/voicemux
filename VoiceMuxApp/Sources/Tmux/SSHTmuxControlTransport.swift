@preconcurrency import Citadel
import Foundation
import NIO
import NIOConcurrencyHelpers
@preconcurrency import NIOSSH

struct SSHTmuxControlConfiguration: Sendable {
    let host: String
    let port: Int
    let authenticationMethod: @Sendable () throws -> SSHAuthenticationMethod
    let hostKeyValidator: SSHHostKeyValidator
    let connectTimeout: TimeAmount
    let authenticationTimeout: TimeAmount?
    let onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)?
    let controlNoResponseTimeout: TimeAmount
    let tmuxExecutable: String
    let sessionName: String
    let sessionOpening: SessionOpening
    let initialViewport: TmuxControlViewport
    let traceFlowID: String?
    let sshRootKey: VoiceMuxSSHRootKey?

    init(
        host: String,
        port: Int = 22,
        authenticationMethod: @escaping @Sendable () throws -> SSHAuthenticationMethod,
        hostKeyValidator: SSHHostKeyValidator,
        connectTimeout: TimeAmount = .seconds(30),
        authenticationTimeout: TimeAmount? = nil,
        onTailscaleSSHCheck: (@Sendable (TailscaleSSHCheckEvent) -> Void)? = nil,
        controlNoResponseTimeout: TimeAmount = .seconds(15),
        tmuxExecutable: String = "tmux",
        sessionName: String,
        sessionOpening: SessionOpening = .attach,
        initialViewport: TmuxControlViewport = .default,
        traceFlowID: String? = nil,
        sshRootKey: VoiceMuxSSHRootKey? = nil
    ) {
        self.host = host
        self.port = port
        self.authenticationMethod = authenticationMethod
        self.hostKeyValidator = hostKeyValidator
        self.connectTimeout = connectTimeout
        self.authenticationTimeout = authenticationTimeout
        self.onTailscaleSSHCheck = onTailscaleSSHCheck
        self.controlNoResponseTimeout = controlNoResponseTimeout
        self.tmuxExecutable = tmuxExecutable
        self.sessionName = sessionName
        self.sessionOpening = sessionOpening
        self.initialViewport = initialViewport
        self.traceFlowID = traceFlowID
        self.sshRootKey = sshRootKey
    }

    var sshRootConfiguration: VoiceMuxSSHRootConfiguration {
        VoiceMuxSSHRootConfiguration(
            host: host,
            port: port,
            authenticationMethod: authenticationMethod,
            hostKeyValidator: hostKeyValidator,
            connectTimeout: connectTimeout,
            authenticationTimeout: authenticationTimeout,
            onTailscaleSSHCheck: onTailscaleSSHCheck
        )
    }
}

final class SSHTmuxControlChannelCompletionState: @unchecked Sendable {
    private let lock = NIOLock()
    private var didFinish = false
    private var exitStatus: Int?

    func recordExitStatus(_ status: Int) {
        lock.withLock {
            exitStatus = status
        }
    }

    func finish(
        _ error: Error?,
        diagnostics: SSHTmuxStartupDiagnostics?
    ) -> Result<Void, Error>? {
        lock.withLock {
            guard !didFinish else { return nil }
            didFinish = true

            if let execError = error as? VoiceMuxSSHExecSessionError,
               execError == .requestFailed {
                return .failure(
                    SSHTmuxControlTransportError.channelRequestFailed(
                        .exec,
                        diagnostics: diagnostics
                    )
                )
            }

            if let error {
                return .failure(error)
            }

            if let exitStatus, exitStatus != 0 {
                return .failure(
                    SSHTmuxControlTransportError.remoteExit(
                        exitStatus,
                        diagnostics: diagnostics
                    )
                )
            }

            return .success(())
        }
    }
}

private extension Result where Success == Void, Failure == Error {
    var failure: Error? {
        switch self {
        case .success:
            return nil
        case .failure(let error):
            return error
        }
    }
}

final class SSHTmuxControlFirstOutputGate: @unchecked Sendable {
    private let lock = NIOLock()
    private let promise: EventLoopPromise<Void>
    private var isCompleted = false

    init(promise: EventLoopPromise<Void>) {
        self.promise = promise
    }

    func succeed() {
        complete {
            promise.succeed(())
        }
    }

    func fail(_ error: Error) {
        complete {
            promise.fail(error)
        }
    }

    private func complete(_ body: () -> Void) {
        let shouldComplete = lock.withLock {
            guard !isCompleted else { return false }
            isCompleted = true
            return true
        }

        guard shouldComplete else { return }
        body()
    }
}

enum SSHTmuxControlTransportError: LocalizedError, Equatable, CustomStringConvertible {
    case remoteExit(Int, diagnostics: SSHTmuxStartupDiagnostics? = nil)
    case channelRequestFailed(SSHTmuxControlChannelRequestKind, diagnostics: SSHTmuxStartupDiagnostics? = nil)
    case unsupportedInboundChannel
    case alreadyStarted
    case closed
    case stalePreparedConnection
    case controlSessionNoResponse(TimeAmount)
    /// A channel open on the connection got no answer, so the connection was closed as dead.
    case connectionUnresponsive
    /// The keepalive closed the connection: it went quiet and didn't answer a probe.
    case keepaliveTimeout
    /// The network path changed and the connection didn't answer the check that followed, so it was closed.
    case pathChanged

    var description: String {
        switch self {
        case .remoteExit(let code, let diagnostics):
            return Self.describe(
                "remoteExit(\(code))",
                diagnostics: diagnostics
            )
        case .channelRequestFailed(let request, let diagnostics):
            return Self.describe(
                "SSH \(request.description) request failed",
                diagnostics: diagnostics
            )
        case .unsupportedInboundChannel:
            return "unsupportedInboundChannel"
        case .alreadyStarted:
            return "alreadyStarted"
        case .closed:
            return "closed"
        case .stalePreparedConnection:
            return "stalePreparedConnection"
        case .controlSessionNoResponse(let timeout):
            return "tmux control session produced no output within \(timeout)"
        case .connectionUnresponsive:
            return "connectionUnresponsive"
        case .keepaliveTimeout:
            return "keepaliveTimeout"
        case .pathChanged:
            return "pathChanged"
        }
    }

    var errorDescription: String? {
        switch self {
        case .remoteExit(let code, _):
            return "The remote tmux control session exited with status \(code)."
        case .channelRequestFailed(let request, _):
            return "The SSH server rejected the \(request.description) request."
        case .unsupportedInboundChannel:
            return "VoiceMux received an unexpected SSH channel type."
        case .alreadyStarted:
            return "The tmux control transport has already started."
        case .closed:
            return "The tmux control transport has already been closed."
        case .stalePreparedConnection:
            return "The prepared SSH root reservation is no longer valid."
        case .controlSessionNoResponse(let timeout):
            return "The remote tmux control session produced no output within \(timeout)."
        case .connectionUnresponsive, .keepaliveTimeout, .pathChanged:
            return "The server stopped answering."
        }
    }

    private static func describe(
        _ base: String,
        diagnostics: SSHTmuxStartupDiagnostics?
    ) -> String {
        guard let diagnostics else { return base }
        return "\(base) \(diagnostics)"
    }
}

private extension TmuxControlTransportCloseDisposition {
    var sshRootLeaseDisposition: VoiceMuxSSHRootLeaseDisposition {
        switch self {
        case .reusable:
            return .reusable
        case .invalidated:
            return .invalidated
        }
    }
}

actor SSHTmuxControlTransport: TmuxControlTransport, TmuxControlTransportLivenessChecking, TmuxControlTransportVisibility {
    /// What the control channel's end reports: the reason VoiceMux closed the connection, when it closed it as
    /// dead (the keepalive, the check after a network change), so the reconnect after it says so; else `error`.
    static func finishError(closeCause: VoiceMuxSSHRootCloseCause?, error: (any Error)?) -> (any Error)? {
        switch closeCause {
        case .keepalive: SSHTmuxControlTransportError.keepaliveTimeout
        case .pathChange: SSHTmuxControlTransportError.pathChanged
        case nil: error
        }
    }

    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let configuration: SSHTmuxControlConfiguration
    private let inboundStream: SSHTmuxControlInboundStream
    private let sshRootService: VoiceMuxSSHRootService?

    private var pendingWrites: [Data] = []
    private var preparedRoot: VoiceMuxSSHPreparedRoot?
    private var connection: SSHTmuxControlConnection?
    private var hasStarted = false
    private var isClosed = false
    /// Whether the session is the one on screen, as a session starts out; its connection is told once started.
    private var isShown = true
    private let shownHolder = UUID()
    /// The connection the session runs on, once started, which its being shown marks.
    private var markedRoot: VoiceMuxSSHRoot?

    init(
        configuration: SSHTmuxControlConfiguration,
        sshRootService: VoiceMuxSSHRootService? = nil
    ) {
        self.configuration = configuration
        self.sshRootService = sshRootService
        let inboundStream = SSHTmuxControlInboundStream()
        self.inboundStream = inboundStream
        self.receivedBytes = inboundStream.receivedBytes
    }

    func prepare() async {
        guard !isClosed, preparedRoot == nil, connection == nil, !hasStarted else { return }

        let prepared = await makePreparedRoot()
        // start() or close() can run while the root is being prepared; a root they no longer want is let go.
        guard !isClosed, preparedRoot == nil, connection == nil, !hasStarted else {
            await prepared.cancelAndCleanup()
            return
        }
        preparedRoot = prepared
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !isClosed else { throw SSHTmuxControlTransportError.closed }
        guard !hasStarted else { throw SSHTmuxControlTransportError.alreadyStarted }
        hasStarted = true

        let start = GhosttyRuntimeTrace.nowNanos()
        GhosttyRuntimeTrace.latency(
            "transport.start begin host=\(configuration.host):\(configuration.port) session=\(configuration.sessionName)"
        )
        let preparedRoot: VoiceMuxSSHPreparedRoot
        if let existingPreparedRoot = self.preparedRoot {
            preparedRoot = existingPreparedRoot
        } else {
            preparedRoot = await makePreparedRoot()
            guard !isClosed else {
                await preparedRoot.cancelAndCleanup()
                throw SSHTmuxControlTransportError.closed
            }
        }
        self.preparedRoot = preparedRoot
        let startupTrace = preparedRoot.trace
        var startedConnection: SSHTmuxControlConnection?
        let establishedConnection: SSHTmuxControlConnection
        do {
            let claimedConnection = try await claimStartupRoot(startingWith: preparedRoot)
            let startupViewport = initialViewport ?? configuration.initialViewport
            GhosttyRuntimeTrace.tmuxViewport(
                "startup.attach session=\(configuration.sessionName) viewport=\(GhosttyRuntimeTrace.viewportDescription(startupViewport)) initialProvided=\(initialViewport != nil)"
            )
            establishedConnection = try await SSHTmuxControlBootstrap.openControlSession(
                using: claimedConnection,
                viewport: startupViewport,
                command: tmuxAttachCommand(viewport: startupViewport),
                controlNoResponseTimeout: configuration.controlNoResponseTimeout,
                trace: startupTrace,
                onOutput: { [inboundStream] data in
                    inboundStream.yield(data)
                },
                onFinish: { [inboundStream, claimedConnection] error in
                    inboundStream.finish(
                        Self.finishError(closeCause: claimedConnection.sshRoot.closeCause, error: error)
                    )
                }
            )
            startedConnection = establishedConnection
            guard !isClosed else { throw SSHTmuxControlTransportError.closed }
            connection = establishedConnection
            startedConnection = nil
            let root = claimedConnection.sshRoot
            markedRoot = root
            root.setServesShownSession(isShown, holder: shownHolder)
        } catch {
            let transportError = translateSSHRootError(error)
            self.preparedRoot = nil
            self.connection = nil
            await startedConnection?.close(
                disposition: closeDispositionAfterStartFailure(transportError)
            )
            throw transportError
        }

        let queuedWrites = pendingWrites
        pendingWrites.removeAll(keepingCapacity: true)
        startupTrace.event(
            "queuedWrites.begin",
            fields: ["count": "\(queuedWrites.count)"]
        )
        do {
            for data in queuedWrites {
                try await establishedConnection.write(data)
            }
        } catch {
            connection = nil
            await establishedConnection.close(disposition: .invalidated)
            throw error
        }
        startupTrace.event(
            "queuedWrites.end",
            fields: ["count": "\(queuedWrites.count)"]
        )
        startupTrace.event(
            "end",
            fields: ["queuedWrites": "\(queuedWrites.count)"]
        )
        GhosttyRuntimeTrace.latency(
            "transport.start end queuedWrites=\(queuedWrites.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
    }

    func serverIdentity() async -> TmuxServerIdentity? {
        connection?.serverIdentity
    }

    func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        guard !isClosed else { throw SSHTmuxControlTransportError.closed }

        let start = GhosttyRuntimeTrace.nowNanos()
        guard let connection else {
            pendingWrites.append(data)
            GhosttyRuntimeTrace.latency(
                "transport.send queued-before-start bytes=\(data.count) pending=\(pendingWrites.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start)) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
            )
            return
        }

        GhosttyRuntimeTrace.latency(
            "transport.send begin bytes=\(data.count) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
        )
        try await connection.write(data)
        GhosttyRuntimeTrace.latency(
            "transport.send end bytes=\(data.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
    }

    func isControlChannelActive() async -> Bool {
        guard !isClosed, let connection else { return false }
        return connection.isControlChannelActive
    }

#if DEBUG
    var hasStartedForTesting: Bool {
        hasStarted
    }
#endif

    func setServesShownSession(_ shown: Bool) async {
        isShown = shown
        markedRoot?.setServesShownSession(shown, holder: shownHolder)
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        markedRoot?.setServesShownSession(false, holder: shownHolder)
        markedRoot = nil
        let activeConnection = connection
        let pendingPreparedRoot = preparedRoot
        connection = nil
        preparedRoot = nil
        isClosed = true
        if let activeConnection {
            await activeConnection.close(disposition: disposition)
        }
        if let pendingPreparedRoot {
            Task {
                await pendingPreparedRoot.cancelAndCleanup()
            }
        }
        inboundStream.finish(nil)
    }

    private func closeDispositionAfterStartFailure(_ error: any Error) -> TmuxControlTransportCloseDisposition {
        if let transportError = error as? SSHTmuxControlTransportError,
           transportError == .closed {
            return .reusable
        }

        return .invalidated
    }

    private func translateSSHRootError(_ error: any Error) -> any Error {
        guard let rootError = error as? VoiceMuxSSHRootServiceError else {
            return error
        }

        switch rootError {
        case .unsupportedInboundChannel:
            return SSHTmuxControlTransportError.unsupportedInboundChannel
        case .closed:
            return SSHTmuxControlTransportError.closed
        case .stalePreparedRoot:
            return SSHTmuxControlTransportError.stalePreparedConnection
        case .channelOpenTimedOut:
            return SSHTmuxControlTransportError.connectionUnresponsive
        }
    }

    /// The root the session starts on. A prepared root whose authentication had already finished when the session
    /// opened may be out of date: the server, the network or the trusted host key can have changed since. If it
    /// can't be claimed, it is let go and one current attempt from the pool decides. A root still authenticating
    /// when the session opened is the session's own attempt, and its failure stands.
    private func claimStartupRoot(
        startingWith prepared: VoiceMuxSSHPreparedRoot
    ) async throws -> VoiceMuxSSHClaimedRoot {
        let wasFinished = prepared.isFinished
        do {
            return try await claim(prepared)
        } catch {
            guard wasFinished, !isClosed, !Task.isCancelled, !(error is CancellationError) else { throw error }
            prepared.trace.event("preparedRoot.replaced", fields: ["error": VoiceMuxLogger.errorLabel(error)])
            let current = await makePreparedRoot()
            guard !isClosed else {
                await current.cancelAndCleanup()
                throw SSHTmuxControlTransportError.closed
            }
            guard !Task.isCancelled else {
                await current.cancelAndCleanup()
                throw CancellationError()
            }
            preparedRoot = current
            return try await claim(current)
        }
    }

    /// While `prepared` is authenticating it is `preparedRoot`, so a close() meanwhile lets go of it.
    private func claim(_ prepared: VoiceMuxSSHPreparedRoot) async throws -> VoiceMuxSSHClaimedRoot {
        let sshRoot: VoiceMuxSSHRoot
        do {
            sshRoot = try await prepared.trace.stage("sshRoot.ready") {
                try await prepared.sshRoot()
            }
        } catch {
            preparedRoot = nil
            throw error
        }
        preparedRoot = nil
        guard !isClosed else { throw SSHTmuxControlTransportError.closed }
        guard sshRoot.rootChannel.isActive else {
            await prepared.cancelAndCleanup()
            throw VoiceMuxSSHRootServiceError.stalePreparedRoot
        }
        let claimedConnection = try await prepared.claim(sshRoot, consumer: .tmuxControl, trace: prepared.trace)
        guard !isClosed else {
            await claimedConnection.release(.reusable)
            throw SSHTmuxControlTransportError.closed
        }
        return claimedConnection
    }

    private func makePreparedRoot() async -> VoiceMuxSSHPreparedRoot {
        let configuration = self.configuration
        let startupTrace = VoiceMuxTransportStartupTrace(flowID: configuration.traceFlowID)
        startupTrace.event(
            "begin",
            fields: [
                "host": configuration.host,
                "port": "\(configuration.port)",
                "session": configuration.sessionName,
            ]
        )

        if let sshRootService,
           let rootKey = configuration.sshRootKey {
            return await sshRootService.preparedRoot(
                for: rootKey,
                configuration: configuration.sshRootConfiguration,
                trace: startupTrace
            )
        }

        return VoiceMuxSSHPreparedRoot.dedicated(
            configuration: configuration.sshRootConfiguration,
            trace: startupTrace
        )
    }

    private func tmuxAttachCommand(viewport: TmuxControlViewport) -> String {
        SSHTmuxControlCommandBuilder.controlSessionCommand(
            tmuxExecutable: configuration.tmuxExecutable,
            sessionName: configuration.sessionName,
            opening: configuration.sessionOpening,
            initialViewport: viewport
        )
    }
}

private final class SSHTmuxControlViewportTraceState: @unchecked Sendable {
    private let lock = NIOLock()
    private var viewport: TmuxControlViewport

    init(viewport: TmuxControlViewport) {
        self.viewport = viewport
    }

    func description() -> String {
        lock.withLock {
            GhosttyRuntimeTrace.viewportDescription(viewport)
        }
    }
}

private func traceControlByteChunk(
    _ data: Data,
    direction: String,
    source: String,
    viewportDescription: String
) {
    guard GhosttyRuntimeTrace.tmuxViewportEnabled, !data.isEmpty else { return }

    GhosttyRuntimeTrace.tmuxViewport(
        "io.chunk dir=\(direction) source=\(source) chunkBytes=\(data.count) viewport=\(viewportDescription) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 220))"
    )
}

private final class SSHTmuxControlConnection: @unchecked Sendable {
    private let execConnection: VoiceMuxSSHExecConnection
    private let viewportTraceState: SSHTmuxControlViewportTraceState
    /// The tmux server and session the launch script found before tmux started.
    let serverIdentity: TmuxServerIdentity?

    init(
        execConnection: VoiceMuxSSHExecConnection,
        viewportTraceState: SSHTmuxControlViewportTraceState,
        serverIdentity: TmuxServerIdentity?
    ) {
        self.execConnection = execConnection
        self.viewportTraceState = viewportTraceState
        self.serverIdentity = serverIdentity
    }

    var isControlChannelActive: Bool {
        execConnection.isActive
    }

    func write(_ data: Data) async throws {
        guard !data.isEmpty else { return }

        traceControlByteChunk(
            data,
            direction: "tx",
            source: "ssh.writeAndFlush",
            viewportDescription: viewportTraceState.description()
        )
        let start = GhosttyRuntimeTrace.nowNanos()
        GhosttyRuntimeTrace.latency(
            "ssh.writeAndFlush begin bytes=\(data.count) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
        )
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ssh.writeAndFlush.begin",
            fields: [
                "bytes": "\(data.count)",
                "wall_ns": "\(GhosttyRuntimeTrace.wallNanos())",
            ],
            at: start
        )
        do {
            try await execConnection.write(data)
        } catch {
            GhosttyRuntimeTrace.flowEndIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "ssh.writeAndFlush.failed",
                fields: [
                    "bytes": "\(data.count)",
                    "error": String(describing: error),
                ]
            )
            throw error
        }
        GhosttyRuntimeTrace.latency(
            "ssh.writeAndFlush end bytes=\(data.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ssh.writeAndFlush.end",
            fields: [
                "bytes": "\(data.count)",
                "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: start),
            ]
        )
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        await execConnection.close(disposition: disposition.sshRootLeaseDisposition)
    }
}

private enum SSHTmuxControlBootstrap {
    static func activateControlSession(
        using claimedConnection: VoiceMuxSSHClaimedRoot,
        viewport: TmuxControlViewport,
        command: String,
        controlNoResponseTimeout: TimeAmount,
        trace: VoiceMuxTransportStartupTrace,
        onOutput: @escaping @Sendable (Data) -> Void,
        onFinish: @escaping @Sendable (Error?) -> Void
    ) async throws -> SSHTmuxControlConnection {
        let viewportTraceState = SSHTmuxControlViewportTraceState(viewport: viewport)
        let firstOutputPromise = claimedConnection.sshRoot.rootChannel.eventLoop.makePromise(
            of: Void.self
        )
        let firstOutputGate = SSHTmuxControlFirstOutputGate(promise: firstOutputPromise)
        let router = SSHTmuxControlChannelDataRouter()
        let completionState = SSHTmuxControlChannelCompletionState()

        GhosttyRuntimeTrace.tmuxViewport(
            "startup.exec.request viewport=\(GhosttyRuntimeTrace.viewportDescription(viewport)) commandBytes=\(command.lengthOfBytes(using: .utf8)) preview=\(GhosttyRuntimeTrace.tracePreview(Data(command.utf8), limit: 220))"
        )

        // `tmux -C` (never `-CC`, which wraps the stream in a DCS envelope)
        // runs on a raw pseudo-terminal: the bytes are those of a plain exec
        // channel, and sshd hangs up the client when the channel or the
        // connection goes away. tmux (through 3.7) never finishes exiting a
        // control client whose output cannot drain, so without the hangup a
        // dropped connection or a killed app can leave a stuck client on the
        // server. TERM is exported by the remote command line, and the client
        // size comes from refresh-client, not the pty.
        let execConnection = try await VoiceMuxSSHExecSession.open(
            using: claimedConnection,
            command: command,
            pseudoTerminal: true,
            trace: trace,
            onData: { type, data in
                switch router.route(type: type, data: data) {
                case .controlOutput(let output, let isFirst):
                    traceControlByteChunk(
                        output,
                        direction: "rx",
                        source: "ssh.channelRead",
                        viewportDescription: viewportTraceState.description()
                    )
                    GhosttyRuntimeTrace.latency(
                        "ssh.channelRead bytes=\(output.count) preview=\(GhosttyRuntimeTrace.tracePreview(output, limit: 160))"
                    )
                    if isFirst {
                        firstOutputGate.succeed()
                        trace.event(
                            "firstOutput",
                            fields: [
                                "bytes": "\(output.count)",
                                "preview": GhosttyRuntimeTrace.tracePreview(output, limit: 80),
                            ]
                        )
                    }
                    onOutput(output)
                case .startupOutput:
                    GhosttyRuntimeTrace.latency(
                        "ssh.channelRead.startup bytes=\(data.count) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
                    )
                case .stderr:
                    GhosttyRuntimeTrace.latency(
                        "ssh.channelRead.stderr bytes=\(data.count) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
                    )
                case .extendedData:
                    GhosttyRuntimeTrace.latency(
                        "ssh.channelRead.extended type=\(type.description) bytes=\(data.count) preview=\(GhosttyRuntimeTrace.tracePreview(data, limit: 160))"
                    )
                }
            },
            onFinish: { exitStatus, error in
                if let exitStatus {
                    completionState.recordExitStatus(exitStatus)
                }
                guard let completion = completionState.finish(
                    error,
                    diagnostics: router.diagnostics
                ) else {
                    return
                }
                let failure = completion.failure
                firstOutputGate.fail(
                    failure ?? SSHTmuxControlTransportError.controlSessionNoResponse(
                        controlNoResponseTimeout
                    )
                )
                onFinish(failure)
            }
        )

        let firstOutputTimeout = claimedConnection.sshRoot.rootChannel.eventLoop.scheduleTask(
            deadline: .now() + controlNoResponseTimeout
        ) { [firstOutputGate] in
            firstOutputGate.fail(
                SSHTmuxControlTransportError.controlSessionNoResponse(controlNoResponseTimeout)
            )
        }
        do {
            try await trace.stage(
                "controlSession.firstOutput",
                fields: ["timeout": "\(controlNoResponseTimeout)"]
            ) {
                try await firstOutputPromise.futureResult.get()
            }
            firstOutputTimeout.cancel()
        } catch {
            firstOutputTimeout.cancel()
            await execConnection.close(disposition: .invalidated)
            throw error
        }
        trace.event("bootstrap.connected")

        return SSHTmuxControlConnection(
            execConnection: execConnection,
            viewportTraceState: viewportTraceState,
            serverIdentity: router.serverIdentity
        )
    }

    static func openControlSession(
        using claimedConnection: VoiceMuxSSHClaimedRoot,
        viewport: TmuxControlViewport,
        command: String,
        controlNoResponseTimeout: TimeAmount,
        trace: VoiceMuxTransportStartupTrace,
        onOutput: @escaping @Sendable (Data) -> Void,
        onFinish: @escaping @Sendable (Error?) -> Void
    ) async throws -> SSHTmuxControlConnection {
        try await activateControlSession(
            using: claimedConnection,
            viewport: viewport,
            command: command,
            controlNoResponseTimeout: controlNoResponseTimeout,
            trace: trace,
            onOutput: onOutput,
            onFinish: onFinish
        )
    }
}
