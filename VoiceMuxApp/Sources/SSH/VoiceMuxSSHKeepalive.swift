import Foundation

/// A connection the keepalive watches.
protocol VoiceMuxSSHKeepaliveTarget: AnyObject, Sendable {
    /// Whether the connection is still open; the keepalive stops once it isn't.
    var isOpen: Bool { get }
    /// How long since bytes last arrived from the server.
    var timeSinceInbound: Duration { get }
    /// Whether anything uses the connection: a pooled one nothing leases only waits to close idle, and isn't probed.
    var isInUse: Bool { get }
    /// Probes the connection and closes it as dead when the probe goes unanswered.
    func probeForKeepalive() async
}

/// Notices a connection that went silent: one that has heard nothing for `keepaliveIdleInterval` is probed, and a
/// probe left unanswered for `VoiceMuxSSHRoot.channelOpenDeadline` closes it, so its sessions reconnect within about
/// 20 s instead of waiting minutes for TCP to give up. A connection with traffic arriving is never probed, nor one
/// nothing uses.
struct VoiceMuxSSHKeepalive {
    static let keepaliveIdleInterval: Duration = .seconds(10)

    static func shouldProbe(lastInbound: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        now - lastInbound >= keepaliveIdleInterval
    }

    /// The shortest wait between checks, so a connection that stays idle after an answered probe isn't polled
    /// in a tight loop.
    static let minimumWait: Duration = .seconds(1)

    /// Runs until the target closes or the task is cancelled. Each wait lasts until the connection will have been
    /// idle for `keepaliveIdleInterval`, so a silent connection is probed 10 s after its last byte, not up to 20 s.
    /// Waits are measured from the moment they start, so a clock that jumps ahead (the app resumed after a long
    /// suspension) wakes the loop once, not once per interval missed.
    static func run<C: Clock>(
        on target: some VoiceMuxSSHKeepaliveTarget,
        clock: C
    ) async where C.Instant == ContinuousClock.Instant {
        while target.isOpen {
            let wait = max(keepaliveIdleInterval - target.timeSinceInbound, minimumWait)
            do {
                try await clock.sleep(for: wait)
            } catch {
                return
            }
            guard !Task.isCancelled, target.isOpen else { return }
            let now = clock.now
            if target.isInUse, shouldProbe(lastInbound: now - target.timeSinceInbound, now: now) {
                await target.probeForKeepalive()
            }
        }
    }
}
