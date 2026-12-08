import Foundation

/// A connection the keepalive watches.
protocol VoiceMuxSSHKeepaliveTarget: AnyObject, Sendable {
    /// Whether the connection is still open; the keepalive stops once it isn't.
    var isOpen: Bool { get }
    /// How long since bytes last arrived from the server.
    var timeSinceInbound: Duration { get }
    /// Whether anything uses the connection: a pooled one nothing leases only waits to close idle, and isn't probed.
    var isInUse: Bool { get }
    /// How long the connection may stay quiet before it's probed: `shownIdleInterval` while it serves the session on
    /// screen, `backgroundIdleInterval` otherwise.
    var idleInterval: Duration { get }
    /// Probes the connection and closes it as dead when the probe goes unanswered.
    func probeForKeepalive() async
}

/// Notices a connection that went silent: one that has heard nothing for its `idleInterval` is probed, and a probe
/// left unanswered for `VoiceMuxSSHRoot.channelOpenDeadline` closes it, so its sessions reconnect instead of waiting
/// minutes for TCP to give up. A connection with traffic arriving is never probed, nor one nothing uses.
///
/// Each probe is a round trip that wakes the radio, and an idle tmux sends nothing, so a quiet session's connection
/// is probed for as long as it's open. The session on screen is the one whose dead link the user would see, so its
/// connection is probed after 10 s, a dead one closing about 20 s after it went quiet; one serving only sessions in
/// the background waits 45 s, a quarter of the round trips, still under the minute after which some mobile networks
/// and NATs drop an idle TCP connection, and closes within about a minute. Shown again, a connection quiet for 10 s
/// or more is probed at once (`run(probeAtOnce:)`).
struct VoiceMuxSSHKeepalive {
    static let shownIdleInterval: Duration = .seconds(10)
    static let backgroundIdleInterval: Duration = .seconds(45)

    static func shouldProbe(
        lastInbound: ContinuousClock.Instant, now: ContinuousClock.Instant, interval: Duration = shownIdleInterval
    ) -> Bool {
        now - lastInbound >= interval
    }

    /// The shortest wait between checks, so a connection that stays idle after an answered probe isn't polled
    /// in a tight loop.
    static let minimumWait: Duration = .seconds(1)

    /// Runs until the target closes or the task is cancelled. Each wait lasts until the connection will have been
    /// idle for its `idleInterval`, so a silent connection is probed that long after its last byte, not up to twice
    /// it. Waits are measured from the moment they start, so a clock that jumps ahead (the app resumed after a long
    /// suspension) wakes the loop once, not once per interval missed. With `probeAtOnce`, a connection already quiet
    /// for its interval is probed before the first wait.
    static func run<C: Clock>(
        on target: some VoiceMuxSSHKeepaliveTarget,
        clock: C,
        probeAtOnce: Bool = false
    ) async where C.Instant == ContinuousClock.Instant {
        if probeAtOnce, target.isOpen, target.isInUse, target.timeSinceInbound >= target.idleInterval {
            await target.probeForKeepalive()
        }
        while target.isOpen {
            let wait = max(target.idleInterval - target.timeSinceInbound, minimumWait)
            do {
                try await clock.sleep(for: wait)
            } catch {
                return
            }
            guard !Task.isCancelled, target.isOpen else { return }
            let now = clock.now
            let interval = target.idleInterval
            if target.isInUse, shouldProbe(lastInbound: now - target.timeSinceInbound, now: now, interval: interval) {
                await target.probeForKeepalive()
            }
        }
    }
}
