import AVFoundation
import UIKit

/// An audio engine that can be built and prepared ahead of a dictation, then started by it.
protocol GhosttyEarlyEngine: AnyObject {
    /// Builds and prepares the engine; false when it couldn't, and it isn't kept.
    func prepareAhead() -> Bool
    /// Whether the input it was prepared for is still the one the session has.
    func matchesCurrentInput() -> Bool
    /// Lets the prepared engine go, putting back what preparing changed.
    func releaseAhead()
}

/// Settings' "Prepare microphone early" experiment, off unless turned on. With it on, the mic's touch-down (once
/// `GhosttyDictationAudioSession` has turned the session on) also builds and prepares the audio engine, about 80 ms
/// on a phone, so the tap only starts it. Nothing earlier prepares it: preparing sets a recording category, which
/// stopped other apps' audio when it ran as the app came back. The engine goes when the touch is cancelled, the
/// composer closes, the app goes to the background, or the experiment is turned off; with it off nothing is built
/// ahead.
final class GhosttyEarlyMicrophone<Engine: GhosttyEarlyEngine>: @unchecked Sendable {
    private let isEnabled: () -> Bool
    private let makeEngine: () -> Engine
    private let queue = DispatchQueue(label: "io.github.brock8503.voicemux.early-microphone", qos: .userInitiated)
    private var engine: Engine?
    private var observation: NSObjectProtocol?
    // On `queue`.
    private var requests = 0

    init(isEnabled: @escaping () -> Bool, makeEngine: @escaping () -> Engine, notificationCenter: NotificationCenter) {
        self.isEnabled = isEnabled
        self.makeEngine = makeEngine
        observation = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.release("background")
        }
    }

    func prepareIfEnabled() {
        queue.async { [self] in requests += 1 }
        guard isEnabled() else { return }
        queue.async { [self] in
            guard engine == nil else { return }
            let startedAt = GhosttyRuntimeTrace.nowNanos()
            let made = makeEngine()
            guard made.prepareAhead() else {
                made.releaseAhead()
                VoiceMuxLog.info(.dictation, "engine.prepareSkipped", [:])
                return
            }
            engine = made
            GhosttyDictationStartClock.shared.mark(.enginePrepared)
            VoiceMuxLog.info(.dictation, "engine.prepared", [
                "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt)
            ])
        }
    }

    /// The prepared engine, for a capture to start, once; nil when there's none or its input has changed.
    func takePrepared() -> Engine? {
        queue.sync {
            guard let prepared = engine else { return nil }
            engine = nil
            guard prepared.matchesCurrentInput() else {
                prepared.releaseAhead()
                VoiceMuxLog.info(.dictation, "engine.discarded", ["reason": "inputChanged"])
                return nil
            }
            VoiceMuxLog.info(.dictation, "engine.taken", [:])
            return prepared
        }
    }

    func release(_ reason: String) {
        queue.async { [self] in
            guard let prepared = engine else { return }
            engine = nil
            prepared.releaseAhead()
            VoiceMuxLog.info(.dictation, "engine.released", ["reason": reason])
        }
    }

    /// How many times preparing has been asked for, the experiment on or off.
    var prepareRequests: Int { queue.sync { requests } }

    /// Waits for the work asked for so far.
    func drain() {
        queue.sync {}
    }
}

/// The app's "Prepare microphone early" experiment and its engine.
enum GhosttyMicrophoneEarly {
    static let defaultsKey = "dictation.prepareMicrophoneEarly"

    static let shared = GhosttyEarlyMicrophone(
        isEnabled: { UserDefaults.standard.bool(forKey: defaultsKey) },
        makeEngine: { GhosttyEarlyAudioEngine() },
        notificationCenter: .default
    )

    static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func set(_ isOn: Bool, in defaults: UserDefaults) {
        defaults.set(isOn, forKey: defaultsKey)
        VoiceMuxLog.info(.settings, "prepareMicrophoneEarly.changed", ["on": isOn])
        if !isOn { shared.release("settingOff") }
    }
}

/// An AVAudioEngine whose input is read and prepared ahead. The input only has a format once the session's
/// category records, so preparing sets it (without turning the session on), unless the agent's voice conversation
/// has it, and letting the engine go puts the earlier category back unless another has set its own since.
final class GhosttyEarlyAudioEngine: GhosttyEarlyEngine {
    let engine = AVAudioEngine()
    private struct Category {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    private var earlierCategory: Category?

    func prepareAhead() -> Bool {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord else { return false }
        do {
            earlierCategory = Category(category: session.category, mode: session.mode, options: session.categoryOptions)
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        } catch {
            VoiceMuxLog.warning(.dictation, "engine.categoryFailed", [:], error: error)
            return false
        }
        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { return false }
        engine.prepare()
        return true
    }

    func matchesCurrentInput() -> Bool {
        let rate = engine.inputNode.outputFormat(forBus: 0).sampleRate
        return rate > 0 && rate == AVAudioSession.sharedInstance().sampleRate
    }

    func releaseAhead() {
        engine.reset()
        guard let earlier = earlierCategory else { return }
        earlierCategory = nil
        // Someone else, such as the agent's voice conversation, has set it since: theirs stays.
        guard AVAudioSession.sharedInstance().category == .record else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(
                earlier.category, mode: earlier.mode, options: earlier.options
            )
        } catch {
            VoiceMuxLog.warning(.dictation, "engine.categoryRestoreFailed", [:], error: error)
        }
    }
}
