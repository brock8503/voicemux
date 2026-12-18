import AVFAudio
import Combine
import Foundation

/// The composer's on-device dictation, as the agent's voice conversation hands the microphone to and from it.
@MainActor protocol AgentDictationControlling: AnyObject {
    var isDictating: Bool { get }
    /// While set, starting dictation does nothing.
    var isDictationBlocked: Bool { get set }
    /// Stops dictation, committing what was heard to the draft, and returns only once the capture session
    /// has torn down and deactivated the audio session, so the microphone is free for the agent.
    func finishDictation() async
    /// Stops dictation at once without waiting for its final transcript, keeping what was heard so far in the
    /// draft. A `finishDictation()` still waiting returns.
    func stopDictationImmediately()
}

extension GhosttyComposerModel: AgentDictationControlling {}

/// Asks for the microphone, once per app install as iOS asks it; later calls answer at once.
@MainActor protocol AgentMicrophonePermission: Sendable {
    func request() async -> Bool
}

struct LiveAgentMicrophonePermission: AgentMicrophonePermission {
    func request() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }
}

/// Always answers `granted`, for UI tests that must not raise the system prompt.
struct FixedAgentMicrophonePermission: AgentMicrophonePermission {
    let granted: Bool
    /// How long the answer takes, as the system's prompt or a slow check would; UI tests set it to start voice
    /// late.
    var delay: Duration = .zero

    func request() async -> Bool {
        if delay > .zero { try? await Task.sleep(for: delay) }
        return granted
    }
}

/// Hands the microphone between the composer's dictation and the agent's voice conversation, so two are
/// never open: starting voice finishes dictation first, and dictation is blocked while voice is live. It also
/// pauses the conversation's microphone when another app (a phone call, Siri) interrupts the audio, until the
/// user resumes it. When the output device goes (AirPods taken out, a Bluetooth drop) it pauses the microphone
/// and the agent's speech, as a media app pauses, so the agent doesn't go on out of the speaker.
@MainActor final class AgentAudioCoordinator: ObservableObject {
    /// What the voice screen tells the user about the microphone, nil when nothing.
    @Published private(set) var banner: String?

    static let interruptedBanner = "Paused for a call. Tap to resume."
    static let outputLostBanner = "Headphones disconnected. Tap to resume."

    /// Whether `banner` asks the user to tap to resume: a call's pause or the headphones' going.
    static func isResumable(_ banner: String?) -> Bool {
        banner == interruptedBanner || banner == outputLostBanner
    }
    static let microphoneDeniedBanner = "VoiceMux can't use the microphone. Allow it in Settings."

    /// What an interruption notification says. Since iOS 16 none comes for an app that was only suspended.
    private struct Interruption: Sendable {
        let type: AVAudioSession.InterruptionType
    }

    private let session: AgentSession
    private let dictation: any AgentDictationControlling
    /// Whether a composer is dictating now, the terminal's or the drawer's, which a check-in waits out.
    var isDictating: Bool { dictation.isDictating || isDrawerDictating() }
    /// Whether the drawer's composer is dictating: its own model, apart from the terminal's `dictation`.
    var isDrawerDictating: @MainActor () -> Bool = { AgentComposerView.isDictating }
    private let permission: any AgentMicrophonePermission
    /// Whether an agent is set up. Without one, voice says so before iOS asks for the microphone, which it
    /// would otherwise ask for a conversation that can't start.
    var isAgentSetUp: @MainActor () -> Bool = { true }
    private let activateAudioSession: @MainActor () -> Void
    /// Waits out `dictationFinishLimit`. Tests inject their own clock.
    private let sleep: @MainActor (Duration) async -> Void
    /// Whether the interruption muted the microphone, so resuming unmutes only what it muted.
    private var mutedByInterruption = false
    /// Whether losing the output device paused the agent's speech, so resuming lets it speak again.
    private var pausedSpeechForOutput = false
    /// The latest change to the microphone. Each waits for the one before, so a resume never overtakes the
    /// interruption's mute.
    private var microphoneChange: Task<Void, Never>?
    private var observations: Set<AnyCancellable> = []

    /// How long a voice start waits for dictation to finish before it stops dictation where it is: a
    /// recognizer that never delivers its final result must not keep the conversation from starting.
    static let dictationFinishLimit: Duration = .seconds(2)

    /// `activateAudioSession` reactivates the audio session on resume; tests replace it, and `sleep`.
    init(
        session: AgentSession,
        dictation: any AgentDictationControlling,
        permission: any AgentMicrophonePermission,
        notificationCenter: NotificationCenter = .default,
        activateAudioSession: @escaping @MainActor () -> Void = {
            try? AVAudioSession.sharedInstance().setActive(true)
        },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.dictation = dictation
        self.permission = permission
        self.activateAudioSession = activateAudioSession
        self.sleep = sleep
        session.$phase
            .sink { [weak self] phase in self?.phaseWillChange(to: phase) }
            .store(in: &observations)
        notificationCenter.publisher(for: AVAudioSession.interruptionNotification)
            .compactMap { notification -> Interruption? in
                let info = notification.userInfo
                guard let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return nil }
                return Interruption(type: type)
            }
            // iOS posts interruptions on a thread of its own.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] interruption in
                MainActor.assumeIsolated { self?.handle(interruption) }
            }
            .store(in: &observations)
        // Every route change is logged, whatever its reason, with the ports before and after.
        notificationCenter.publisher(for: AVAudioSession.routeChangeNotification)
            .sink { notification in
                let info = notification.userInfo
                let reason = (info?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
                let previous = info?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                let current = AVAudioSession.sharedInstance().currentRoute
                VoiceMuxLog.info(.audio, "route.changed", [
                    "reason": reason,
                    "old_out": Self.ports(previous?.outputs), "new_out": Self.ports(current.outputs),
                    "old_in": Self.ports(previous?.inputs), "new_in": Self.ports(current.inputs),
                ])
            }
            .store(in: &observations)
        notificationCenter.publisher(for: AVAudioSession.routeChangeNotification)
            .compactMap { notification -> AVAudioSession.RouteChangeReason? in
                (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                    .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            }
            .filter { $0 == .oldDeviceUnavailable }
            // iOS posts route changes on a thread of its own.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.outputDeviceWentAway() }
            }
            .store(in: &observations)
    }

    /// What a voice start carries on while the agent stands by after silence (`AgentCheckInScheduler`); nil else.
    /// Not a plain query: asked only on the user's own start, it also hands them a check-in's call still starting.
    var carryOnStandby: (@MainActor () -> AgentCarryOn?)?

    /// Starts a voice conversation on the voice screen, or brings a live one back to it. Every way into voice
    /// mode comes here. Dictation that is running is finished first, its words kept in the draft, and the
    /// conversation starts only once dictation has let go of the microphone (or `dictationFinishLimit` has
    /// passed). Without the microphone, a text conversation starts instead, in the drawer, and `banner` says
    /// how to allow it. With no agent set up, it says so without asking for the microphone (`isAgentSetUp`).
    ///
    /// The voice screen is the agent's sheet at full height, so from the drawer this only changes its height
    /// (`AgentStartVoiceAction`).
    ///
    /// A check-in (`AgentCheckInScheduler`) starts it on the dock, carrying on the quiet conversation; without the
    /// microphone it starts nothing rather than a text conversation nobody asked for.
    /// False when nothing launched: a carried-on start (a check-in) the microphone refused, or one cancelled while it
    /// waited on dictation or the microphone prompt.
    @discardableResult
    func startVoice(presentation: AgentPresentation = .voice, carryingOn carried: AgentCarryOn? = nil) async -> Bool {
        // The orb in standby is Talk now: the quiet conversation carries on.
        let carried = carried ?? carryOnStandby?()
        guard isAgentSetUp() else {
            // The launch fails at once with "Set up the agent in Settings first."
            VoiceMuxLog.info(.agent, "voice.needsSetup")
            await session.launch(mode: .voice, presentation: .voice)
            return true
        }
        // Blocked from here, so dictation can't take the microphone back while it is handed over.
        dictation.isDictationBlocked = true
        if dictation.isDictating { await finishDictationWithinLimit() }
        if banner == Self.microphoneDeniedBanner { banner = nil }
        guard await permission.request() else {
            VoiceMuxLog.warning(.audio, "microphone.denied")
            dictation.isDictationBlocked = false
            banner = Self.microphoneDeniedBanner
            guard carried == nil else { return false }
            await session.launch(mode: .text, presentation: .expanded)
            return true
        }
        // Stopped while it waited (a check-in's start, the app gone to the background): nothing launches.
        guard !Task.isCancelled else {
            dictation.isDictationBlocked = false
            return false
        }
        await session.launch(mode: .voice, presentation: presentation, carryingOn: carried)
        return true
    }

    /// Clears the banner, as its close button does.
    func dismissBanner() {
        banner = nil
    }

    /// Finishes dictation, or stops it where it is once `dictationFinishLimit` has passed without the finish.
    /// Either way it returns only when the finish does, which is once the capture has torn down: a stop makes
    /// the waiting finish return after the teardown, so the conversation never opens the microphone while
    /// dictation's session is still deactivating.
    private func finishDictationWithinLimit() async {
        let limit = Task { @MainActor [dictation, sleep] in
            await sleep(Self.dictationFinishLimit)
            guard !Task.isCancelled else { return }
            dictation.stopDictationImmediately()
        }
        await dictation.finishDictation()
        limit.cancel()
    }

    /// Reactivates the audio session the interruption took, unmutes the microphone it muted, and clears its
    /// banner. The banner's tap calls it.
    func resume() async {
        await resume(unmute: mutedByInterruption)
    }

    /// Mutes or unmutes the conversation's microphone, as the voice screen's mute button and the dock's mic
    /// do. An unmute while an interruption has paused the microphone resumes from it instead, so the audio
    /// session comes back and the banner goes, whichever control the user reached for.
    func setMicMuted(_ muted: Bool) async {
        if !muted, isPausedByInterruption {
            await resume(unmute: true)
            return
        }
        await changeMicrophone { [session] in await session.setMicMuted(muted) }.value
    }

    /// Mutes an open microphone or unmutes a muted one, through `setMicMuted(_:)`.
    func toggleMic() async {
        await setMicMuted(!session.isMicMuted)
    }

    private var isPausedByInterruption: Bool {
        mutedByInterruption || banner == Self.interruptedBanner || banner == Self.outputLostBanner
    }

    private func resume(unmute: Bool) async {
        VoiceMuxLog.info(.audio, "resumed", ["unmute": unmute, "speech": pausedSpeechForOutput])
        if banner == Self.interruptedBanner || banner == Self.outputLostBanner { banner = nil }
        mutedByInterruption = false
        let resumesSpeech = pausedSpeechForOutput
        pausedSpeechForOutput = false
        await changeMicrophone { [session, activateAudioSession] in
            // iOS deactivates the session for the call, and LiveKit doesn't reactivate it on unmute. Whether
            // this brings the microphone back after a real call needs a check on a device.
            activateAudioSession()
            if unmute { await session.setMicMuted(false) }
            if resumesSpeech { await session.setAgentSpeechPaused(false) }
        }.value
    }

    /// The output device went (AirPods out, a Bluetooth drop) during a voice conversation: the microphone and the
    /// agent's speech pause until the user resumes, as a media app pauses rather than going on out of the speaker.
    private func outputDeviceWentAway() {
        guard isVoiceConversation else { return }
        VoiceMuxLog.info(.audio, "outputLost.paused", ["mic_muted": session.isMicMuted])
        banner = Self.outputLostBanner
        let mutes = !session.isMicMuted && !mutedByInterruption
        if mutes { mutedByInterruption = true }
        let pausesSpeech = !pausedSpeechForOutput
        pausedSpeechForOutput = true
        changeMicrophone { [session] in
            if mutes { await session.setMicMuted(true) }
            if pausesSpeech { await session.setAgentSpeechPaused(true) }
        }
    }

    @discardableResult
    private func changeMicrophone(_ change: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = microphoneChange
        let task = Task { @MainActor in
            await previous?.value
            await change()
        }
        microphoneChange = task
        return task
    }

    private var isVoiceConversation: Bool {
        session.mode == .voice && (session.phase == .live || session.phase == .connecting)
    }

    /// `$phase` publishes before the phase lands, so `phase` is the new one and the session is read only
    /// where its mode is already set: a conversation goes live after its mode is.
    private func phaseWillChange(to phase: AgentPhase) {
        switch phase {
        case .idle, .ended, .failed:
            dictation.isDictationBlocked = false
            mutedByInterruption = false
            pausedSpeechForOutput = false
            if banner == Self.interruptedBanner || banner == Self.outputLostBanner { banner = nil }
        case .live:
            dictation.isDictationBlocked = session.mode == .voice
        case .connecting:
            break
        }
    }

    /// Port types only (`BluetoothA2DPOutput`, `Speaker`), never device names.
    private nonisolated static func ports(_ ports: [AVAudioSessionPortDescription]?) -> String {
        guard let ports, !ports.isEmpty else { return "none" }
        return ports.map(\.portType.rawValue).joined(separator: ",")
    }

    private func handle(_ interruption: Interruption) {
        VoiceMuxLog.info(.audio, "interruption", [
            "type": interruption.type == .began ? "began" : "ended", "voice": isVoiceConversation,
        ])
        switch interruption.type {
        case .began:
            guard isVoiceConversation else { return }
            banner = Self.interruptedBanner
            guard !session.isMicMuted, !mutedByInterruption else { return }
            mutedByInterruption = true
            changeMicrophone { [session] in await session.setMicMuted(true) }
        case .ended:
            // Never unmuted on its own: the user may still be on the call. `resume()` unmutes.
            break
        @unknown default:
            break
        }
    }
}
