import Foundation

extension TmuxEscapeHatchPolicy {
    struct Parsed {
        var words: [String]
        /// Why the command can't be checked, for the model; nil when it can.
        var problem: String?
    }

    /// Splits `command` as `words(_:)` does and notes the first thing tmux would read differently from
    /// those words: outside single quotes, a backslash before an ASCII letter or digit or before nothing
    /// (tmux decodes `\e`, `\n`, `\u0023`, `\043` and more into other characters), a `$` that starts an
    /// environment variable, and a `~` that starts a word (a home directory); and an unquoted `;`, which
    /// ends the command.
    ///
    /// It reads Unicode scalars, as tmux's lexer reads bytes: every character tmux treats specially is
    /// ASCII, and a Swift `Character` can join one to a scalar before it (a Prepend scalar such as U+0600)
    /// and hide it.
    static func parse(_ command: String) -> Parsed {
        var lexer = Lexer(scalars: Array(command.unicodeScalars))
        while lexer.index < lexer.scalars.count { lexer.step() }
        if lexer.inWord { lexer.endWord() }
        return Parsed(words: lexer.words, problem: lexer.problem)
    }
}

/// Reads a tmux command one scalar at a time, keeping the word being read, the quote it is in and the first
/// problem found.
private struct Lexer {
    enum Quote { case none, single, double }

    let scalars: [Unicode.Scalar]
    var index = 0
    var words: [String] = []
    var current = String.UnicodeScalarView()
    var inWord = false
    var quote = Quote.none
    var problem: String?

    init(scalars: [Unicode.Scalar]) {
        self.scalars = scalars
    }

    mutating func step() {
        let scalar = scalars[index]
        let previous = index > 0 ? scalars[index - 1] : nil
        let next = index + 1 < scalars.count ? scalars[index + 1] : nil
        index += 1
        if quote == .single {
            readSingleQuoted(scalar)
            return
        }
        switch scalar {
        case "\\":
            readEscape(before: next)
        case "$" where next.map { $0 == "{" || $0 == "_" || TmuxEscapeHatchPolicy.isASCIIAlphanumeric($0) } ?? false:
            note(
                "`$` before a name expands an environment variable when tmux reads the command, which the tmux "
                    + "tool can't check. Put the text in single quotes to keep it literal."
            )
            take(scalar)
        case "~" where previous.map { [" ", "\t", "'", "\""].contains($0) } ?? true:
            note(
                "A `~` that starts a word expands to a home directory when tmux reads the command, which the tmux "
                    + "tool can't check. Put it in single quotes to keep it literal."
            )
            take(scalar)
        default:
            if quote == .double {
                readDoubleQuoted(scalar)
            } else {
                readUnquoted(scalar)
            }
        }
    }

    mutating func endWord() {
        words.append(String(current))
        current = String.UnicodeScalarView()
        inWord = false
    }

    private mutating func note(_ text: String) {
        if problem == nil { problem = text }
    }

    private mutating func take(_ scalar: Unicode.Scalar) {
        current.append(scalar)
        inWord = true
    }

    /// Inside single quotes everything is literal until the closing quote.
    private mutating func readSingleQuoted(_ scalar: Unicode.Scalar) {
        if scalar == "'" {
            quote = .none
        } else {
            current.append(scalar)
        }
    }

    private mutating func readDoubleQuoted(_ scalar: Unicode.Scalar) {
        if scalar == "\"" {
            quote = .none
        } else {
            current.append(scalar)
        }
    }

    /// A backslash outside single quotes: the scalar after it stands for itself.
    private mutating func readEscape(before next: Unicode.Scalar?) {
        inWord = true
        guard let next else {
            note("The tmux command ends in a backslash, which tmux reads as joining the next line. Remove it.")
            return
        }
        if TmuxEscapeHatchPolicy.isASCIIAlphanumeric(next) {
            note(
                "`\\\(next)` is a tmux escape the tmux tool can't check, so it can't run the command. "
                    + "Write the character itself."
            )
        }
        current.append(next)
        index += 1
    }

    private mutating func readUnquoted(_ scalar: Unicode.Scalar) {
        switch scalar {
        case "'":
            quote = .single
            inWord = true
        case "\"":
            quote = .double
            inWord = true
        case ";":
            note(
                "An unquoted `;` starts another tmux command, and the tmux tool runs one command at a time. "
                    + "Send each on its own."
            )
            take(scalar)
        case " ", "\t":
            if inWord { endWord() }
        default:
            take(scalar)
        }
    }
}
