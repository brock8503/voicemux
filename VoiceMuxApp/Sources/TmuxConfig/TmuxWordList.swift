import Foundation

/// Spelling words from `@voicemux-words`, or from the file `@voicemux-words-file` names: words the composers'
/// spell checker should take as spelled right. The rules follow the tmux plugin's `check_words` in
/// `lib/check.awk`.
enum TmuxWordList {
    static let option = "@voicemux-words"
    static let fileOption = "@voicemux-words-file"
    /// Code points in one word.
    static let maxWordCharacters = 64
    static let maxWords = 500
    /// Code points in the file's path.
    static let maxPathCharacters = 1024
    /// The most of the words file the app reads.
    static let maxFileBytes: UInt64 = 64 * 1024

    struct Problem: Equatable {
        let code: TmuxConfigProblemCode
        let message: String
    }

    struct Reading: Equatable {
        var words: [String] = []
        var problems: [Problem] = []
    }

    /// Splits at runs of spaces, tabs, newlines and commas. A word with a control character, or over
    /// `maxWordCharacters`, is dropped and reported, and the rest are kept; past `maxWords` the rest are ignored.
    static func read(_ text: String) -> Reading {
        var reading = Reading()
        let pieces = text.unicodeScalars.split { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "," }
        for piece in pieces {
            let word = String(String.UnicodeScalarView(piece))
            if TmuxConfigGrammar.hasControlCharacter(word) {
                reading.problems.append(
                    Problem(code: .badGrammar, message: "Word \(reading.words.count + 1) has a control character.")
                )
            } else if piece.count > maxWordCharacters {
                reading.problems.append(
                    Problem(code: .tooLong, message: "A word is over \(maxWordCharacters) characters.")
                )
            } else if reading.words.count == maxWords {
                reading.problems.append(
                    Problem(code: .tooMany, message: "More than \(maxWords) words; the rest are ignored.")
                )
                break
            } else {
                reading.words.append(word)
            }
        }
        return reading
    }

    /// Why a words file path is refused, or nil to read it.
    static func pathProblem(_ path: String) -> Problem? {
        if path.isEmpty { return Problem(code: .missingField, message: "The path is empty.") }
        if TmuxConfigGrammar.hasControlCharacter(path) {
            return Problem(code: .badGrammar, message: "The path has a control character.")
        }
        if path.unicodeScalars.count > maxPathCharacters {
            return Problem(code: .tooLong, message: "The path is over \(maxPathCharacters) characters.")
        }
        return nil
    }

    /// The path as SFTP takes it: `~/` is the home directory, where SFTP starts, so it is dropped.
    static func sftpPath(_ path: String) -> String {
        if path == "~" { return "." }
        if path.hasPrefix("~/") { return String(path.dropFirst(2)) }
        return path
    }
}
