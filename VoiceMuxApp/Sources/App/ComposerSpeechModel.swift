import Foundation

/// The recogniser dictation uses, picked in Settings (an experiment; Apple's, as before, unless the user picks
/// another). Read when dictation prepares, so a change applies from the next dictation.
enum ComposerSpeechModel: String, CaseIterable, Identifiable {
    /// Apple's on-device recogniser, as dictation has always used.
    case apple
    /// Apple's, told to expect the user's tmux words and terminal terms (`ComposerDictationWords`). On iOS 26 this
    /// is DictationTranscriber, which takes them, instead of SpeechTranscriber, which ignores them.
    case appleWithWords
    /// Cohere Transcribe 2.0 Nano (Apache-2.0), run on device by FluidAudio. It hears the whole recording at Stop,
    /// so no words show while you speak. Its model downloads when first picked (`ComposerSpeechModelDownloads`).
    case cohereNano
    /// NVIDIA Parakeet Realtime EOU 120M (NVIDIA Open Model License), run on device by FluidAudio. It hears audio
    /// in 320 ms steps, so words show while you speak; English only. Its model downloads when first picked.
    case parakeetRealtime

    static let defaultsKey = "dictation.speechModel"

    static func current(in defaults: UserDefaults = .standard) -> ComposerSpeechModel {
        defaults.string(forKey: defaultsKey).flatMap(ComposerSpeechModel.init(rawValue:)) ?? .apple
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: "Apple"
        case .appleWithWords: "Apple with terminal words"
        case .cohereNano: "Cohere Transcribe Nano"
        case .parakeetRealtime: "NVIDIA Parakeet Realtime"
        }
    }

    /// What the list says under the title: how it hears, whether words show as you speak, and what it costs.
    var detail: String {
        switch self {
        case .apple:
            "Apple’s on-device recogniser. Words show as you speak. Built in."
        case .appleWithWords:
            "Apple’s recogniser, told to expect your tmux words and terms such as tmux, kubectl and TODO. "
                + "Words show as you speak. Built in."
        case .cohereNano:
            "Cohere’s open model, run on this iPhone. Words show after you tap Stop. Downloads about 590 MB."
        case .parakeetRealtime:
            "NVIDIA’s open model, run on this iPhone. Words show as you speak. English only. Downloads about 225 MB."
        }
    }

    /// Whether dictation hands the recogniser `ComposerDictationWords`.
    var expectsTerminalWords: Bool { self == .appleWithWords }

    /// Whether the model must be downloaded before dictation can use it. Until it is, dictation uses Apple's.
    var needsDownload: Bool { self == .cohereNano || self == .parakeetRealtime }

    /// Whether words show in the composer while you speak, or only once you tap Stop.
    var showsWordsWhileSpeaking: Bool { self != .cohereNano }
}
