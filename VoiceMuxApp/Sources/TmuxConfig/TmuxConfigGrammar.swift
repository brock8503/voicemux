import Foundation

enum TmuxConfigGrammarError: Error, Equatable {
    case unterminatedQuote
    case notKeyValue(String)
    case duplicateKey(String)
}

/// The value grammar shared with the tmux plugin's validator (`lib/check.awk`).
/// Both run `tests/vectors.json`, so keep the two in step.
enum TmuxConfigGrammar {
    private static let boolWords: [String: Bool] = [
        "on": true, "yes": true, "true": true, "1": true,
        "off": false, "no": false, "false": false, "0": false,
    ]

    /// `on off yes no true false 1 0`, case-sensitive.
    static func bool(_ s: String) -> Bool? {
        boolWords[s]
    }

    /// Splits on space, tab and newline. A double-quoted part of a word may hold
    /// whitespace; inside it `\"` is a quote and `\\` a backslash, and any other
    /// backslash is literal. Outside quotes a backslash is literal. The quotes
    /// are removed, and `""` is an empty word.
    static func words(_ s: String) throws(TmuxConfigGrammarError) -> [String] {
        var result: [String] = []
        var word = String.UnicodeScalarView()
        var inWord = false
        var inQuote = false
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            i += 1
            if inQuote {
                if c == "\\", i < scalars.count, scalars[i] == "\"" || scalars[i] == "\\" {
                    word.append(scalars[i])
                    i += 1
                } else if c == "\"" {
                    inQuote = false
                } else {
                    word.append(c)
                }
                continue
            }
            if c == " " || c == "\t" || c == "\n" {
                if inWord {
                    result.append(String(word))
                    word = String.UnicodeScalarView()
                    inWord = false
                }
                continue
            }
            inWord = true
            if c == "\"" {
                inQuote = true
            } else {
                word.append(c)
            }
        }
        if inQuote { throw .unterminatedQuote }
        if inWord { result.append(String(word)) }
        return result
    }

    /// `key=value` words. The key is the text before the first `=` of the
    /// decoded word. A word without `=` (or with an empty key) is
    /// `notKeyValue`; a repeated key is `duplicateKey`. Unknown keys are the
    /// caller's to judge.
    static func record(_ s: String) throws(TmuxConfigGrammarError) -> [String: String] {
        var result: [String: String] = [:]
        for word in try words(s) {
            guard let eq = word.firstIndex(of: "="), eq != word.startIndex else {
                throw .notKeyValue(word)
            }
            let key = String(word[..<eq])
            if result[key] != nil { throw .duplicateKey(key) }
            result[key] = String(word[word.index(after: eq)...])
        }
        return result
    }

    /// `^[a-z0-9][a-z0-9_-]{0,31}$`
    /// Whether `s` holds a control character, U+0001 to U+001F or U+007F, as the plugin's `has_control` reads
    /// one.
    static func hasControlCharacter(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x01...0x1F).contains($0.value) || $0.value == 0x7F }
    }

    static func isValidName(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard (1...32).contains(bytes.count) else { return false }
        func lowerOrDigit(_ b: UInt8) -> Bool {
            (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
        }
        guard lowerOrDigit(bytes[0]) else { return false }
        return bytes.dropFirst().allSatisfy { lowerOrDigit($0) || $0 == 0x5F || $0 == 0x2D }
    }
}
