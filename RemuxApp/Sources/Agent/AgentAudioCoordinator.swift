import AVFAudio
import Combine
import Foundation

/// The composer's on-device dictation, as the agent's voice conversation hands the microphone to and from it.
@MainActor protocol AgentDictationControlling: AnyObject {
    var isDictating: Bool { get }
    /// While set, starting dictation does nothing.
    var isDictationBlocked: Bool { get set }
    /// Stops dictation, leaving the draft as it was before dictation began.
    func cancelDictation()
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

    func request() async -> Bool { granted }
}

/// Hands the microphone between the composer's dictation and the agent's voice conversation, so two are
/// never open: starting voice cancels dictation first, and dictation is blocked while voice is live. It also
/// pauses the conversation's microphone when another app (a phone call, Siri) interrupts the audio, until the
/// user resumes it. A route change (AirPods connecting or leaving) is left to the SDK and ends nothing.
@MainActor final class AgentAudioCoordinator: ObservableObject {
    /// What the voice screen tells the user about the microphone, nil when nothing.
    @Published private(set) var banner: String?

    static let interruptedBanner = "Paused for a call. Tap to resume."
    static let microphoneDeniedBanner = "Remux can't use the microphone. Allow it in Settings."

    private let session: AgentSession
    private let dictation: any AgentDictationControlling
    private let permission: any AgentMicrophonePermission
    /// Whether the interruption muted the microphone, so resuming unmutes only what it muted.
    private var mutedByInterruption = false
    private var observations: Set<AnyCancellable> = []

    init(
        session: AgentSession,
        dictation: any AgentDictationControlling,
        permission: any AgentMicrophonePermission,
        notificationCenter: NotificationCenter = .default
    ) {
        self.session = session
        self.dictation = dictation
        self.permission = permission
        session.$phase
            .sink { [weak self] phase in self?.phaseWillChange(to: phase) }
            .store(in: &observations)
        notificationCenter.publisher(for: AVAudioSession.interruptionNotification)
            .compactMap { notification -> AVAudioSession.InterruptionType? in
                (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            }
            // iOS posts interruptions on a thread of its own.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] type in
                MainActor.assumeIsolated { self?.handleInterruption(type) }
            }
            .store(in: &observations)
    }

    /// Starts a voice conversation. Dictation that is running is cancelled first, keeping the draft. Without
    /// the microphone, a text conversation starts instead and `banner` says how to allow it.
    func startVoice() async {
        if dictation.isDictating { dictation.cancelDictation() }
        // Blocked from here, so dictation can't take the microphone while the permission prompt is up.
        dictation.isDictationBlocked = true
        banner = nil
        guard await permission.request() else {
            dictation.isDictationBlocked = false
            banner = Self.microphoneDeniedBanner
            await session.launch(mode: .text)
            return
        }
        await session.launch(mode: .voice)
    }

    /// Unmutes the microphone an interruption muted and clears its banner. The banner's tap calls it.
    func resume() async {
        if banner == Self.interruptedBanner { banner = nil }
        guard mutedByInterruption else { return }
        mutedByInterruption = false
        await session.setMicMuted(false)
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
            if banner == Self.interruptedBanner { banner = nil }
        case .live:
            dictation.isDictationBlocked = session.mode == .voice
        case .connecting:
            break
        }
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType) {
        switch type {
        case .began:
            guard isVoiceConversation else { return }
            banner = Self.interruptedBanner
            guard !session.isMicMuted, !mutedByInterruption else { return }
            mutedByInterruption = true
            Task { await session.setMicMuted(true) }
        case .ended:
            // Never unmuted on its own: the user may still be on the call. `resume()` unmutes.
            break
        @unknown default:
            break
        }
    }
}
