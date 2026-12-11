import Foundation

/// Listening begins once the analyzer is running and the microphone has started, whichever comes last. Not at the
/// microphone's first buffer: iOS delivers it only after 100 ms of audio has filled it, whatever size the tap asks
/// for, and that audio, from the moment the microphone started, still reaches the analyzer.
struct GhosttySpeechAnalyzerListeningGate {
    private var isAnalyzerRunning = false
    private var isMicrophoneRunning = false
    private var isOpen = false

    /// Whether listening begins now.
    mutating func analyzerRunning() -> Bool {
        isAnalyzerRunning = true
        return opens()
    }

    /// Whether listening begins now.
    mutating func microphoneStarted() -> Bool {
        isMicrophoneRunning = true
        return opens()
    }

    private mutating func opens() -> Bool {
        guard isAnalyzerRunning, isMicrophoneRunning, !isOpen else { return false }
        isOpen = true
        return true
    }
}
