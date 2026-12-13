import Foundation

extension GhosttyComposerDictationController {
    /// Dictation that heard nothing, with a send waiting on it (`queued`): the send still goes when the draft
    /// dictation started over (`draft`) has text of its own; with none, it's "No speech detected" as ever.
    nonisolated static func sendsWithoutSpeech(_ draft: String, _ queued: (() -> Void)?) -> Bool {
        queued != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
