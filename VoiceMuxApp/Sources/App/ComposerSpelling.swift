import CryptoKit
import UIKit

/// The composers' text settings: nothing rewrites what is typed, since autocorrect and the smart quotes, dashes
/// and spacing all change shell text (`--` to an en dash, `'` to a curly quote). iOS's own spell checking stays
/// off too: it adds a suggestion bar that makes the keyboard 27 points taller in the composer than in the
/// terminal, so the keyboard would jump each time focus moved. `ComposerSpellChecker` underlines instead.
enum ComposerSpellCheckingTraits {
    @MainActor static func apply(to textView: UITextView) {
        textView.spellCheckingType = .no
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
    }
}

/// A word the composer underlines, by its UTF-16 range in the draft.
struct ComposerMisspelling: Equatable {
    let range: NSRange
    let word: String
}

/// Finds the misspelled words in a draft, with UITextChecker and the shell vocabulary, and the replacements to
/// offer. Only plain words are checked: a token with a digit, a slash, a dash, a dot inside it, a `$` or any
/// other symbol is shell syntax (a flag, a path, a variable, a file name), as is one in capitals or camel case.
@MainActor final class ComposerSpellChecker {
    static let shared = ComposerSpellChecker()

    let vocabulary: ComposerVocabulary
    private let checker = UITextChecker()
    let language: String

    init(vocabulary: ComposerVocabulary = .shared, language: String? = nil) {
        self.vocabulary = vocabulary
        self.language = language ?? Self.preferredLanguage()
        vocabulary.refresh()
    }

    /// The draft's misspelled words. A word that ends at `typingAt`, the caret just after a keystroke, is left
    /// until the user moves on from it, as iOS does.
    func misspellings(in text: String, typingAt caret: Int? = nil) -> [ComposerMisspelling] {
        let string = text as NSString
        var found: [ComposerMisspelling] = []
        for word in Self.checkableWords(in: string) where NSMaxRange(word) != caret {
            let candidate = string.substring(with: word)
                let miss = checker.rangeOfMisspelledWord(
                in: text, range: word, startingAt: word.location, wrap: false, language: language
            )
            if miss.location != NSNotFound {
                found.append(ComposerMisspelling(range: word, word: candidate))
            }
        }
        return found
    }

    /// Up to `maximumGuesses` replacements for `misspelling`, best first: three show, the rest scroll.
    func guesses(for misspelling: ComposerMisspelling, in text: String) -> [String] {
        let guesses = checker.guesses(forWordRange: misspelling.range, in: text, language: language) ?? []
        return Array(guesses.prefix(Self.maximumGuesses))
    }

    static let maximumGuesses = 8

    /// The plain words of `string`: each whitespace-separated token, less the punctuation around it, when what
    /// is left is letters and apostrophes, not all capitals and not camel case.
    static func checkableWords(in string: NSString) -> [NSRange] {
        let edges = CharacterSet(charactersIn: ".,;:!?\"'()[]{}<>")
        var words: [NSRange] = []
        for match in tokenPattern.matches(in: string as String, range: NSRange(location: 0, length: string.length)) {
            var range = match.range
            while range.length > 0,
                  let scalar = UnicodeScalar(string.character(at: range.location)), edges.contains(scalar) {
                range.location += 1
                range.length -= 1
            }
            while range.length > 0,
                  let scalar = UnicodeScalar(string.character(at: NSMaxRange(range) - 1)), edges.contains(scalar) {
                range.length -= 1
            }
            guard range.length > 1 else { continue }
            let word = string.substring(with: range)
            guard word.allSatisfy({ $0.isLetter || $0 == "'" }) else { continue }
            let rest = word.dropFirst()
            // PATH, HEAD; fooBar.
            guard word != word.uppercased(), !rest.contains(where: \.isUppercase) else { continue }
            words.append(range)
        }
        return words
    }

    private static let tokenPattern = NSRegularExpression.constant(pattern: "\\S+")

    /// The user's first language that the checker has, else English.
    private static func preferredLanguage() -> String {
        let available = UITextChecker.availableLanguages
        for language in Locale.preferredLanguages {
            let code = language.replacingOccurrences(of: "-", with: "_")
            if available.contains(code) { return code }
            if let match = available.first(where: { $0.hasPrefix(String(code.prefix(2))) }) { return match }
        }
        return available.contains("en_US") ? "en_US" : (available.first ?? "en_US")
    }
}

/// Words the composers' spell checker should take as spelled right, from somewhere other than the built-in
/// list: the tmux plugin's custom words, for one.
@MainActor protocol ComposerWordListProvider: AnyObject {
    var composerWords: [String] { get }
}

/// The words the spell checker learns: classic shell commands and flags, and whatever the providers add. Each
/// word is taught once; the checker keeps it, so a word the user types isn't underlined.
///
/// The checker keeps learned words across launches, so a provider's word it taught is recorded (in `defaults`),
/// and unlearned once no provider supplies it any more: a server deleted, or opted out of its words. Only a word
/// supplied earlier in this run is unlearned, so a provider that hasn't loaded its words yet takes nothing away.
/// Built-in words, and words the checker knew before a provider supplied them, are never unlearned.
@MainActor final class ComposerVocabulary {
    static let shared = ComposerVocabulary()
    static let providerLearnedWordsKey = "composer.spelling.providerLearnedWords"
    /// The digest of the built-in word list a launch taught the checker (`ShellWordList.digest`).
    static let builtInWordsTaughtKey = "composer.spelling.builtInWordsTaught"

    private var providers: [ObjectIdentifier: () -> [String]] = [:]
    private var taught: Set<String> = []
    /// Provider words supplied at some point in this run.
    private var supplied: Set<String> = []
    /// Provider words this vocabulary taught the checker, in this run or an earlier one.
    private var providerLearned: Set<String>
    private let learn: (String) -> Void
    private let unlearn: (String) -> Void
    private let hasLearned: (String) -> Bool
    private let defaults: UserDefaults?

    init(
        learn: @escaping (String) -> Void = { UITextChecker.learnWord($0) },
        unlearn: @escaping (String) -> Void = { UITextChecker.unlearnWord($0) },
        hasLearned: @escaping (String) -> Bool = { UITextChecker.hasLearnedWord($0) },
        defaults: UserDefaults? = .standard
    ) {
        self.learn = learn
        self.unlearn = unlearn
        self.hasLearned = hasLearned
        self.defaults = defaults
        providerLearned = Set(defaults?.stringArray(forKey: Self.providerLearnedWordsKey) ?? [])
    }

    /// Adds a provider's words now and each time `refresh()` runs. The provider is held weakly.
    func register(_ provider: any ComposerWordListProvider) {
        providers[ObjectIdentifier(provider)] = { [weak provider] in provider?.composerWords ?? [] }
        refresh()
    }

    func unregister(_ provider: any ComposerWordListProvider) {
        providers[ObjectIdentifier(provider)] = nil
    }

    /// Teaches the checker every word not taught yet, the built-in list then the providers', and unlearns the
    /// provider words it taught that no provider supplies now.
    func refresh() {
        let providerWords = Set(providers.values.flatMap { $0() }.compactMap(ShellWordList.normalized))
            .subtracting(ShellWordList.words)
        ComposerDictationWords.update(providerWords: providerWords)
        let dropped = supplied.subtracting(providerWords).intersection(providerLearned)
        supplied.formUnion(providerWords)
        var learnedFromProviders = providerLearned
        for word in dropped {
            unlearn(word)
            learnedFromProviders.remove(word)
            taught.remove(word)
        }
        // The checker keeps what it learns across launches: once a launch taught this list, a later one checks a
        // single word of it rather than each, as each check re-opens the checker's user dictionary (300 ms on the
        // main thread before Home was drawn). A checker that lost it (its dictionary reset) is taught it again.
        let rememberedBuiltIns = !taught.isSuperset(of: ShellWordList.words)
            && defaults?.string(forKey: Self.builtInWordsTaughtKey) == ShellWordList.digest
            && ShellWordList.sentinel.map(hasLearned) == true
        if rememberedBuiltIns { taught.formUnion(ShellWordList.words) }
        let teachesBuiltIns = !taught.isSuperset(of: ShellWordList.words)
        var added = 0
        for word in ShellWordList.words.union(providerWords).subtracting(taught) {
            taught.insert(word)
            guard !hasLearned(word) else { continue }
            learn(word)
            if providerWords.contains(word) { learnedFromProviders.insert(word) }
            added += 1
        }
        if teachesBuiltIns { defaults?.set(ShellWordList.digest, forKey: Self.builtInWordsTaughtKey) }
        if learnedFromProviders != providerLearned {
            providerLearned = learnedFromProviders
            defaults?.set(providerLearned.sorted(), forKey: Self.providerLearnedWordsKey)
        }
        if added > 0 || !dropped.isEmpty {
            VoiceMuxLog.info(.app, "spelling.learned", ["count": added, "unlearned": dropped.count])
        }
    }

    /// Every word taught so far, for the tests.
    var taughtWords: Set<String> { taught }

    /// The provider words this vocabulary taught and will unlearn when they go, for the tests.
    var providerLearnedWords: Set<String> { providerLearned }
}

/// Classic shell commands, tools and common flags, which the spell checker should never underline.
enum ShellWordList {
    /// A word as the checker learns it: trimmed, with leading dashes dropped (`--force` is checked as `force`,
    /// and `-rf` as `rf`), and nothing that is empty or has a space.
    static func normalized(_ raw: String) -> String? {
        var word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while word.hasPrefix("-") { word.removeFirst() }
        guard !word.isEmpty, !word.contains(where: \.isWhitespace) else { return nil }
        return word
    }

    static let words: Set<String> = Set((commands + tools + flags).compactMap(normalized))

    /// The list's digest, the same in every launch while the list is: a launch that taught it records this.
    static let digest: String = SHA256.hash(data: Data(words.sorted().joined(separator: "\n").utf8))
        .map { String(format: "%02x", $0) }.joined()

    /// One word of the list, which a checker that still has the list knows.
    static let sentinel: String? = words.min()

    static let commands = [
        "ls", "cd", "pwd", "mkdir", "rmdir", "rm", "cp", "mv", "ln", "touch", "cat", "less", "more", "head", "tail",
        "grep", "egrep", "fgrep", "rg", "ag", "ack", "sed", "awk", "gawk", "cut", "tr", "sort", "uniq", "wc", "tee",
        "xargs", "find", "fd", "fzf", "locate", "which", "whereis", "whoami", "chmod", "chown", "chgrp", "umask",
        "sudo", "su", "doas", "ps", "pgrep", "pkill", "kill", "killall", "htop", "btop", "top", "nice", "renice",
        "nohup", "jobs", "fg", "bg", "disown", "df", "du", "lsof", "uname", "uptime", "dmesg", "journalctl",
        "systemctl", "launchctl", "crontab", "env", "printenv", "export", "unset", "alias", "unalias", "echo",
        "printf", "eval", "exec", "source", "zsh", "bash", "fish", "sh", "tmux", "screen", "ssh", "scp", "sftp",
        "rsync", "curl", "wget", "ping", "dig", "nslookup", "traceroute", "netstat", "ss", "ifconfig", "ip",
        "tar", "gzip", "gunzip", "zip", "unzip", "xz", "bzip2", "zstd", "diff", "patch", "cmp", "file", "stat",
        "chroot", "mount", "umount", "basename", "dirname", "realpath", "readlink", "mktemp", "seq", "yes",
        "sleep", "watch", "time", "date", "cal", "clear", "history", "man", "tldr", "vim", "nvim", "vi", "nano",
        "emacs", "jq", "yq", "tput", "stty", "ulimit", "hexdump", "xxd", "od", "strings", "base64", "md5sum",
        "sha256sum", "shasum", "openssl", "gpg",
    ]

    static let tools = [
        "git", "gh", "hg", "svn", "make", "cmake", "ninja", "bazel", "gcc", "clang", "cc", "ld", "lldb", "gdb",
        "npm", "npx", "pnpm", "yarn", "node", "deno", "bun", "pip", "pip3", "pipx", "python", "python3", "uv",
        "poetry", "ruby", "gem", "bundle", "rake", "go", "cargo", "rustc", "rustup", "java", "javac", "mvn",
        "gradle", "kotlin", "swift", "swiftc", "xcodebuild", "xcrun", "simctl", "xcodegen", "pod", "brew",
        "apt", "dpkg", "yum", "dnf", "pacman", "apk", "snap", "nix", "docker", "podman", "kubectl", "kubectx",
        "helm", "k9s", "minikube", "terraform", "ansible", "aws", "gcloud", "az", "heroku", "vercel", "fly",
        "psql", "mysql", "sqlite3", "redis", "mongosh", "claude", "codex", "tig", "lazygit", "delta", "bat",
        "eza", "exa", "zoxide", "direnv", "asdf", "mise", "nvm", "pyenv", "rbenv", "tailscale", "mosh",
    ]

    static let flags = [
        "-a", "-al", "-la", "-lh", "-rf", "-fr", "-r", "-R", "-f", "-v", "-vv", "-n", "-i", "-e", "-x", "-p", "-h",
        "--help", "--version", "--verbose", "--force", "--recursive", "--dry-run", "--all", "--global",
        "--amend", "--no-edit", "--rebase", "--onto", "--hard", "--soft", "--staged", "--cached", "--oneline",
        "--graph", "--stat", "--patch", "--follow", "--porcelain", "--depth", "--prune", "--tags", "--upstream",
        "--set-upstream", "--force-with-lease", "--no-verify", "--interactive", "--continue", "--abort",
        "--save-dev", "--frozen-lockfile", "--watch", "--release", "--debug", "--quiet", "--output", "--json",
        "--namespace", "--context", "--selector", "--rm", "--detach", "--env", "--volume", "--workdir",
    ]
}

/// One composer's spelling: it draws the red underline on the text view and, when the caret lands on an
/// underlined word, offers that word's replacements in the bar on top of the keyboard
/// (`ComposerSuggestionBar`). Typing, or moving the caret off the word, closes the bar.
@MainActor final class ComposerSpellingModel: ObservableObject {
    struct Choices: Equatable {
        let misspelling: ComposerMisspelling
        let guesses: [String]
    }

    @Published private(set) var choices: Choices?
    /// The underlined words, for the UI tests' marker: XCUITest can't see an underline.
    @Published private(set) var flaggedWords: [String] = []
    /// For the UI tests' marker too: the last selection, "location,length", and "judged" or "skipped" (a selection
    /// change from typing or a programmatic set isn't judged).
    @Published private(set) var selectionProbe = "Underlined words"

    let checker: ComposerSpellChecker
    private weak var textView: UITextView?
    private var misspellings: [ComposerMisspelling] = []
    /// Told the text after a replacement, so the draft's binding follows.
    var onTextReplaced: ((String) -> Void)?
    private let publishesFlaggedWords: Bool

    init(checker: ComposerSpellChecker = .shared, publishesFlaggedWords: Bool = false) {
        self.checker = checker
        self.publishesFlaggedWords = publishesFlaggedWords
    }

    static let underline: [NSAttributedString.Key: Any] = [
        .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
        .underlineColor: UIColor.systemRed,
    ]

    /// After a keystroke: the word being typed isn't judged until the user moves on.
    func textDidChange(in textView: UITextView) {
        let caret = textView.selectedRange
        recheck(textView, typingAt: caret.length == 0 ? caret.location : nil)
        choices = nil
    }

    /// After the text was set from outside (a send cleared it, dictation filled it).
    func textWasReplaced(in textView: UITextView) {
        recheck(textView, typingAt: nil)
        choices = nil
    }

    /// The caret moved by a tap or an arrow key, not by typing (`isJudged`): the words are judged again, and when
    /// the caret is on an underlined word its choices are offered.
    func selectionDidChange(in textView: UITextView, isJudged: Bool = true) {
        if publishesFlaggedWords {
            let range = textView.selectedRange
            selectionProbe = "\(range.location),\(range.length),\(isJudged ? "judged" : "skipped")"
        }
        guard isJudged else { return }
        recheck(textView, typingAt: nil)
        let caret = textView.selectedRange
        guard caret.length == 0,
              let hit = misspellings.first(where: { caret.location >= $0.range.location && caret.location <= NSMaxRange($0.range) })
        else {
            choices = nil
            return
        }
        guard choices?.misspelling != hit else { return }
        choices = Choices(misspelling: hit, guesses: checker.guesses(for: hit, in: textView.text))
    }

    func dismiss() {
        choices = nil
    }

    /// Puts `guess` in place of the word, as a typed edit (so it undoes). The word itself, the bar's first choice,
    /// keeps it as typed and closes the bar.
    func pick(_ guess: String) {
        if let choices, guess == choices.misspelling.word {
            VoiceMuxLog.info(.app, "spelling.keep")
            dismiss()
            return
        }
        guard let textView, let choices, let range = currentRange(of: choices.misspelling, in: textView),
              let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else {
            dismiss()
            return
        }
        VoiceMuxLog.info(.app, "spelling.pick", ["choice": choices.guesses.firstIndex(of: guess) ?? -1])
        textView.replace(textRange, withText: guess)
        onTextReplaced?(textView.text)
        recheck(textView, typingAt: nil)
        self.choices = nil
    }

    private func currentRange(of misspelling: ComposerMisspelling, in textView: UITextView) -> NSRange? {
        let text = textView.text as NSString
        guard NSMaxRange(misspelling.range) <= text.length,
              text.substring(with: misspelling.range) == misspelling.word else { return nil }
        return misspelling.range
    }

    private func recheck(_ textView: UITextView, typingAt caret: Int?) {
        self.textView = textView
        // Not mid-composition: the marked text's own styling is the keyboard's.
        guard textView.markedTextRange == nil else { return }
        let found = checker.misspellings(in: textView.text, typingAt: caret)
        if found != misspellings || !hasDrawn(found, in: textView) {
            misspellings = found
            draw(found, in: textView)
        }
        if publishesFlaggedWords {
            let words = found.map(\.word)
            if words != flaggedWords { flaggedWords = words }
        }
    }

    /// Whether the underline is on the text as `found` says: setting the text drops it.
    private func hasDrawn(_ found: [ComposerMisspelling], in textView: UITextView) -> Bool {
        let storage = textView.textStorage
        var drawn: [NSRange] = []
        storage.enumerateAttribute(.underlineColor, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { drawn.append(range) }
        }
        return drawn == found.map(\.range)
    }

    private func draw(_ found: [ComposerMisspelling], in textView: UITextView) {
        let storage = textView.textStorage
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        for key in Self.underline.keys { storage.removeAttribute(key, range: all) }
        for miss in found where NSMaxRange(miss.range) <= storage.length {
            storage.addAttributes(Self.underline, range: miss.range)
        }
        storage.endEditing()
        // What is typed next doesn't carry the underline of the word before it.
        for key in Self.underline.keys { textView.typingAttributes[key] = nil }
    }
}
