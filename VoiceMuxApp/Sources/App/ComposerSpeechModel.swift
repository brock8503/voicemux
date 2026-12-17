import Foundation

/// The recogniser dictation uses, picked in Settings (an experiment; Apple's, as before, unless the user picks
/// another). Read when dictation prepares, so a change applies from the next dictation.
enum ComposerSpeechModel: String, CaseIterable, Identifiable {
    /// Apple's on-device recogniser, as dictation has always used.
    case apple
    /// Apple's, told to expect the user's tmux words and terminal terms (`ComposerDictationWords`). On iOS 26 this
    /// is DictationTranscriber, which takes them, instead of SpeechTranscriber, which ignores them.
    case appleWithWords

    static let defaultsKey = "dictation.speechModel"

    static func current(in defaults: UserDefaults = .standard) -> ComposerSpeechModel {
        defaults.string(forKey: defaultsKey).flatMap(ComposerSpeechModel.init(rawValue:)) ?? .apple
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: "Apple"
        case .appleWithWords: "Apple with terminal words"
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
        }
    }

    /// Whether dictation hands the recogniser `ComposerDictationWords`.
    var expectsTerminalWords: Bool { self == .appleWithWords }
}
