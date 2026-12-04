import UIKit

/// How the composers check spelling: iOS's red underline on unknown words, and nothing that rewrites what is
/// typed. Autocorrect and the smart quotes, dashes and spacing all change shell text (`--` to an en dash, `'` to
/// a curly quote), so they stay off.
enum ComposerSpellCheckingTraits {
    @MainActor static func apply(to textView: UITextView) {
        textView.spellCheckingType = .yes
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
    }
}

/// Words the composers' spell checker should take as spelled right, from somewhere other than the built-in
/// list: the tmux plugin's custom words, for one.
@MainActor protocol ComposerWordListProvider: AnyObject {
    var composerWords: [String] { get }
}

/// The words the spell checker learns: classic shell commands and flags, and whatever the providers add. Each
/// word is taught once; the checker keeps it, so a word the user types isn't underlined.
@MainActor final class ComposerVocabulary {
    static let shared = ComposerVocabulary()

    private var providers: [ObjectIdentifier: () -> [String]] = [:]
    private var taught: Set<String> = []
    private let learn: (String) -> Void
    private let hasLearned: (String) -> Bool

    init(
        learn: @escaping (String) -> Void = { UITextChecker.learnWord($0) },
        hasLearned: @escaping (String) -> Bool = { UITextChecker.hasLearnedWord($0) }
    ) {
        self.learn = learn
        self.hasLearned = hasLearned
    }

    /// Adds a provider's words now and each time `refresh()` runs. The provider is held weakly.
    func register(_ provider: any ComposerWordListProvider) {
        providers[ObjectIdentifier(provider)] = { [weak provider] in provider?.composerWords ?? [] }
        refresh()
    }

    func unregister(_ provider: any ComposerWordListProvider) {
        providers[ObjectIdentifier(provider)] = nil
    }

    /// Teaches the checker every word not taught yet: the built-in list, then the providers'.
    func refresh() {
        let words = ShellWordList.words.union(providers.values.flatMap { $0() }.compactMap(ShellWordList.normalized))
        var added = 0
        for word in words.subtracting(taught) {
            taught.insert(word)
            guard !hasLearned(word) else { continue }
            learn(word)
            added += 1
        }
        if added > 0 {
            VoiceMuxLog.info(.app, "spelling.learned", ["count": added])
        }
    }

    /// Every word taught so far, for the tests.
    var taughtWords: Set<String> { taught }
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
