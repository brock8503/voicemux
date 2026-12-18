import AVFoundation
import SwiftUI

/// The process-wide audio session, as dictation turns it on and off.
protocol GhosttyAudioSessionControlling: Sendable {
    func activateForDictation() throws
    func deactivateNotifyingOthers() throws
}

struct GhosttySystemAudioSession: GhosttyAudioSessionControlling {
    func activateForDictation() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
    }

    func deactivateNotifyingOthers() throws {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Holds the audio session on for whoever needs it, and turns it off, letting other audio come back, once no one
/// does. The mic's touch-down takes a hold, so the session (about 100 ms on a phone) turns on while the finger is
/// still down; the tap that follows keeps that hold until the capture it starts takes it over, and a touch that is
/// cancelled or slides off lets it go. Only the tap starts capture: no audio is recorded for a touch alone.
/// With Settings' "Prepare microphone early" on, the touch-down also prepares the audio engine once the session is
/// on (`prepareEngine`), and a touch that goes without a capture lets it go (`releaseEngine`). Nothing before the
/// touch sets the category or reads the input, so other apps' audio plays on until the mic is touched.
final class GhosttyDictationAudioSession: @unchecked Sendable {
    static let shared = GhosttyDictationAudioSession(
        audio: GhosttySystemAudioSession(), releaseGrace: .milliseconds(80), unclaimedTapHold: .seconds(8),
        prepareEngine: { GhosttyMicrophoneEarly.shared.prepareIfEnabled() },
        releaseEngine: { GhosttyMicrophoneEarly.shared.release($0) }
    )

    private let audio: any GhosttyAudioSessionControlling
    /// How long after the finger lifts a tap has to arrive before the touch counts as cancelled.
    private let releaseGrace: Duration
    /// How long a tap's hold waits for its capture, which may never start, as when the start fails first.
    private let unclaimedTapHold: Duration
    private let prepareEngine: @Sendable () -> Void
    private let releaseEngine: @Sendable (String) -> Void
    private let queue = DispatchQueue(
        label: "io.github.brock8503.voicemux.dictation-audio-session", qos: .userInitiated
    )

    // On `queue`.
    private var holds = 0
    private var pressHolds = 0
    private var tapHolds = 0

    @MainActor private var isPressing = false
    @MainActor private var release: Task<Void, Never>?

    init(
        audio: any GhosttyAudioSessionControlling, releaseGrace: Duration, unclaimedTapHold: Duration,
        prepareEngine: @escaping @Sendable () -> Void = {},
        releaseEngine: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.audio = audio
        self.releaseGrace = releaseGrace
        self.unclaimedTapHold = unclaimedTapHold
        self.prepareEngine = prepareEngine
        self.releaseEngine = releaseEngine
    }

    var holdCount: Int { queue.sync { holds } }

    /// The mic button's pressed state: down turns the session on; up without a tap soon after turns it off.
    @MainActor
    func pressChanged(_ isPressed: Bool) {
        if isPressed {
            // A finger back on within a lift's grace is the same touch: its hold stays.
            release?.cancel()
            guard !isPressing else { return }
            isPressing = true
            GhosttyDictationStartClock.shared.mark(.touchDown)
            queue.async { [self] in
                let startedAt = GhosttyRuntimeTrace.nowNanos()
                let wasOn = holds > 0
                do {
                    try acquire()
                    pressHolds += 1
                    GhosttyDictationStartClock.shared.mark(.audioSessionOn)
                    prepareEngine()
                    VoiceMuxLog.info(.dictation, "audioSession.touchDown", [
                        "activated": !wasOn, "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt)
                    ])
                } catch {
                    VoiceMuxLog.warning(.dictation, "audioSession.touchDownFailed", [:], error: error)
                }
            }
        } else if isPressing {
            release = Task { [self, releaseGrace] in
                try? await Task.sleep(for: releaseGrace)
                guard !Task.isCancelled, isPressing else { return }
                isPressing = false
                queue.async { [self] in
                    guard pressHolds > 0 else { return }
                    pressHolds -= 1
                    releaseEngine("touchCancelled")
                    releaseHold()
                    VoiceMuxLog.info(.dictation, "audioSession.touchCancelled", ["deactivated": holds == 0])
                }
            }
        }
    }

    /// The mic button's tap: the touch's hold waits for the capture `start` begins.
    @MainActor
    func tapped(then start: () -> Void) {
        GhosttyDictationStartClock.shared.mark(.tap)
        if isPressing {
            isPressing = false
            release?.cancel()
            queue.async { [self] in
                guard pressHolds > 0 else { return }
                pressHolds -= 1
                tapHolds += 1
                queue.asyncAfter(deadline: .now() + unclaimedTapHold.timeInterval) { [self] in
                    guard tapHolds > 0 else { return }
                    tapHolds -= 1
                    releaseEngine("tapUnclaimed")
                    releaseHold()
                    VoiceMuxLog.info(.dictation, "audioSession.tapUnclaimed", ["deactivated": holds == 0])
                }
            }
        }
        start()
    }

    /// The capture's hold, taking over a tap's.
    func acquireForCapture() throws {
        try queue.sync {
            try acquire()
            if tapHolds > 0 {
                tapHolds -= 1
                releaseHold()
            }
        }
    }

    func releaseForCapture() {
        queue.sync { releaseHold() }
    }

    /// Waits for the session work asked for so far.
    func drain() async {
        for _ in 0..<3 { await Task.yield() }
        queue.sync {}
    }

    /// Waits for a lifted touch's grace to run out.
    @MainActor
    func settleRelease() async {
        await release?.value
    }

    private func acquire() throws {
        if holds == 0 { try audio.activateForDictation() }
        holds += 1
    }

    private func releaseHold() {
        guard holds > 0 else { return }
        holds -= 1
        guard holds == 0 else { return }
        do {
            try audio.deactivateNotifyingOthers()
        } catch {
            VoiceMuxLog.warning(.dictation, "audioSession.deactivateFailed", [:], error: error)
        }
    }
}

/// The composer's press style, telling `GhosttyDictationAudioSession` when the mic is pressed and let go.
struct GhosttyDictationPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GhosttyComposerPressButtonStyle().makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, isPressed in
                GhosttyDictationAudioSession.shared.pressChanged(isPressed)
            }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
