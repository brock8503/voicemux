import Foundation

/// Bounds the tmux output the app has read off the SSH channel but not yet fed to its session. The channel reads
/// on demand: each delivery asks for the next (`readOn`) while what is unfed stays under `highWater`; past it
/// reading stops until the feed drains to `lowWater`. With no read pending the channel's window fills, sshd stops
/// reading the pane's output, and tmux falls behind on its own side, where its `pause-after` pauses the pane and
/// the viewer recaptures it, instead of the app queueing a flood without limit and keystrokes waiting behind it.
final class SSHTmuxInboundFlow: @unchecked Sendable {
    /// About a second of a flood at the feed's pace on a phone: with the channel's 2 MB window, the most the app
    /// holds unfed.
    static let defaultHighWater = 1 << 20
    static let defaultLowWater = 256 << 10

    private let highWater: Int
    private let lowWater: Int
    private let lock = NSLock()
    private var unfed = 0
    private var stalled = false
    private var read: (@Sendable () -> Void)?

    init(highWater: Int = defaultHighWater, lowWater: Int = defaultLowWater) {
        self.highWater = highWater
        self.lowWater = lowWater
    }

    /// A channel is open: asks for its first read, and for each next one through `read`. A transport that opens
    /// another channel starts over, as nothing of the last one's output is still to come.
    func start(reading read: @escaping @Sendable () -> Void) {
        lock.withLock {
            self.read = read
            unfed = 0
            stalled = false
        }
        read()
    }

    /// `count` bytes the session will feed came in: past the high-water mark, reading stops.
    func delivered(_ count: Int) {
        lock.withLock {
            unfed += count
            if unfed >= highWater { stalled = true }
        }
    }

    /// The channel delivered something: asks for the next read, unless reading stopped at the high-water mark.
    func readOn() {
        let next = lock.withLock { stalled ? nil : read }
        next?()
    }

    /// The session fed `count` bytes: reading stopped at the high-water mark resumes once the feed has drained.
    func fed(_ count: Int) {
        let next: (@Sendable () -> Void)? = lock.withLock {
            unfed = max(unfed - count, 0)
            guard stalled, unfed <= lowWater else { return nil }
            stalled = false
            return read
        }
        next?()
    }
}

extension SSHTmuxControlTransport {
    nonisolated func fed(byteCount: Int) {
        inboundStream.flow.fed(byteCount)
    }
}

extension VoiceMuxSSHExecRequest {
    /// `tmux -C` on a raw pseudo-terminal, read on demand (`SSHTmuxInboundFlow`).
    static func tmuxControl(_ command: String, trace: VoiceMuxTransportStartupTrace) -> Self {
        Self(command: command, pseudoTerminal: true, readsOnDemand: true, trace: trace)
    }
}

extension VoiceMuxTransportStartupTrace {
    /// The control channel's first output, for the startup trace.
    func firstOutput(_ output: Data) {
        event("firstOutput", fields: [
            "bytes": "\(output.count)",
            "preview": GhosttyRuntimeTrace.tracePreview(output, limit: 80),
        ])
    }
}
