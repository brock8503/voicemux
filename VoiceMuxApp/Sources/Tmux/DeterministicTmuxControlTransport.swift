import Foundation

actor DeterministicTmuxControlTransport: TmuxControlTransport {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    /// What the transport sends once started, made from the client's size then.
    private let chunks: @Sendable (TmuxControlViewport?) -> [Data]
    private var started = false
    private var sentCommands: [Data] = []
    /// The tmux server and session it says it attached to; nil for none, as an older tmux says.
    private let identity: TmuxServerIdentity?

    init(chunks: [Data], serverIdentity: TmuxServerIdentity? = nil) {
        self.init(serverIdentity: serverIdentity) { _ in chunks }
    }

    /// Sends what `chunks` makes from the viewport the client starts at, as tmux sizes its only client's window.
    init(serverIdentity: TmuxServerIdentity? = nil, chunks: @escaping @Sendable (TmuxControlViewport?) -> [Data]) {
        self.chunks = chunks
        identity = serverIdentity

        var capturedContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !started else { return }
        started = true

        for chunk in chunks(initialViewport) {
            continuation.yield(chunk)
        }
    }

    func serverIdentity() async -> TmuxServerIdentity? {
        identity
    }

    func send(_ data: Data) async throws {
        sentCommands.append(data)
        if TmuxControlClientExit.isRequested(in: data) {
            continuation.finish()
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        _ = disposition
        continuation.finish()
    }

    func commandsSentByGhostty() -> [Data] {
        sentCommands
    }
}
