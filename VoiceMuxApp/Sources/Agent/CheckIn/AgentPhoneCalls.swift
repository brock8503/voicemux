import CallKit

/// Whether the user is on a phone call (a cellular, FaceTime or VoIP call iOS knows of), for check-ins to wait out.
/// An app in front during a call keeps running, and an interruption only mutes the agent's microphone.
@MainActor
enum AgentPhoneCalls {
    private static let observer = CXCallObserver()

    static var isActive: Bool { observer.calls.contains { !$0.hasEnded } }
}
