import Foundation

protocol TmuxControlTransport: Sendable {
    var receivedBytes: AsyncThrowingStream<Data, Error> { get }

    /// Starts authentication/root transport work that does not allocate the
    /// terminal session channel and does not depend on the terminal viewport.
    /// Implementations must keep this idempotent; `start()` remains the point
    /// where the transport becomes usable and queued writes may flush.
    func prepare() async
    func start(initialViewport: TmuxControlViewport?) async throws
    func send(_ data: Data) async throws
    func close(disposition: TmuxControlTransportCloseDisposition) async
    /// After `start`: the tmux server and session the channel attached to, when the transport can tell.
    func serverIdentity() async -> TmuxServerIdentity?
    /// The session has fed `byteCount` bytes of what `receivedBytes` gave it, so a transport that bounds what is
    /// read but not yet fed can read on.
    func fed(byteCount: Int)
}

protocol TmuxControlTransportLivenessChecking: Sendable {
    func isControlChannelActive() async -> Bool
}

/// A transport whose connection's keepalive follows whether its session is the one on screen.
protocol TmuxControlTransportVisibility: Sendable {
    func setServesShownSession(_ shown: Bool) async
}

/// A transport that can reattach to the session the last client attached to when no session has its name any more:
/// it was renamed while the link was down (`SSHTmuxControlCommandBuilder`). Told before `start`.
protocol TmuxControlTransportReattaching: Sendable {
    func reattach(byIDIfRenamed server: TmuxServerIdentity) async
}

/// The control-mode command VoiceMux sends to end its own tmux client. tmux then
/// flushes the client's pending output and closes the channel; transports that
/// emulate tmux finish their inbound stream when they see it.
enum TmuxControlClientExit {
    static let command = "detach-client"

    static func isRequested(in data: Data) -> Bool {
        data.split(separator: UInt8(ascii: "\n")).contains(Data(command.utf8))
    }
}

enum TmuxControlTransportCloseDisposition: Equatable, Sendable {
    case reusable
    case invalidated
}

extension TmuxControlTransport {
    func prepare() async {}
    func serverIdentity() async -> TmuxServerIdentity? { nil }
    func fed(byteCount: Int) {}
}
