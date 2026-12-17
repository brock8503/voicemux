import Foundation
import os

/// The words dictation is told to expect: the user's own tmux words first (`TmuxComposerWords`: `@voicemux-words`,
/// its words file, alias and collection names), then terminal words a recogniser tends to hear as English
/// ("tmux" as "T Max"). Never typed text or command lines. Read off the main thread by the dictation backends.
enum ComposerDictationWords {
    /// Apple asks for a short list; past about 100 phrases the hints weaken and the recogniser slows.
    static let limit = 100

    /// Terminal words a recogniser mishears, in the order they are kept when the list is full.
    static let terminalWords = [
        "tmux", "kubectl", "TODO", "git", "ssh", "sudo", "grep", "npm", "pnpm", "npx", "rsync", "mosh", "vim",
        "nvim", "zsh", "chmod", "chown", "mkdir", "cd", "ls", "rm", "jq", "yq", "curl", "brew", "pip", "uv",
        "xcodebuild", "xcrun", "simctl", "xcodegen", "docker", "podman", "helm", "k9s", "terraform", "gcloud",
        "systemctl", "journalctl", "launchctl", "lsof", "pgrep", "pkill", "htop", "fzf", "rg", "repo", "README",
        "localhost", "stdout", "stderr", "env", "config", "regex", "JSON", "YAML", "API", "CLI", "PR", "CI",
        "rebase", "stash", "diff", "commit", "Claude", "codex"
    ]

    private static let store = OSAllocatedUnfairLock(initialState: terminalWords)

    /// The phrases for the next dictation.
    static var current: [String] { store.withLock { $0 } }

    /// The phrases, when Settings' speech model takes them (`ComposerSpeechModel.expectsTerminalWords`); else none.
    static var forCurrentModel: [String] { ComposerSpeechModel.current().expectsTerminalWords ? current : [] }

    /// Takes the providers' words, as `ComposerVocabulary.refresh()` sees them.
    static func update(providerWords: some Sequence<String>) {
        let phrases = phrases(providerWords: providerWords)
        store.withLock { $0 = phrases }
    }

    /// The user's words (sorted, so a launch gives the same list), then the terminal words, no word twice
    /// (case ignored), cut at `limit`.
    static func phrases(providerWords: some Sequence<String>) -> [String] {
        var seen: Set<String> = []
        var phrases: [String] = []
        for word in providerWords.sorted() + terminalWords where phrases.count < limit {
            guard word.count > 1, seen.insert(word.lowercased()).inserted else { continue }
            phrases.append(word)
        }
        return phrases
    }
}
