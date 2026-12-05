import Foundation

/// What a tap on the terminal's text opens: a file path or a local web address printed there. Stricter than a
/// selection's Preview action, since a tap that finds nothing brings the keyboard up instead.
enum TerminalPreviewTapTarget {
    /// Punctuation that ends a sentence, trimmed from a word's end.
    private static let trailingPunctuation: Set<Character> = [".", ",", ":", ";", "!", "?", ")", "]", "'", "\""]

    /// The preview a tap on `word` opens, if it reads as a file path or a local web address.
    /// `explicitTarget` is a hyperlink's destination the program printed (OSC 8), which is taken as it is.
    static func candidate(for word: String, explicitTarget: String? = nil) -> TerminalPreviewCandidate? {
        if let explicitTarget {
            return TerminalPreviewCandidate(selection: word, explicitTarget: explicitTarget)
        }
        var value = Substring(word.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = value.first, "\"'([<`".contains(first) { value.removeFirst() }
        while let last = value.last, trailingPunctuation.contains(last) { value.removeLast() }
        if let localhost = TerminalPreviewLocalhostTarget(selection: String(value)) {
            return TerminalPreviewCandidate(selection: localhost.url.absoluteString)
        }
        // A `grep -n` match or a compiler location, `path:42:7: error`, names the path before its first colon.
        let path = String(value.prefix { $0 != ":" })
        guard looksLikePath(path) else { return nil }
        return TerminalPreviewCandidate(selection: path)
    }

    static func looksLikePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains(":"), !path.hasPrefix("~"), !path.hasPrefix("-") else { return false }
        if path.hasPrefix("/") { return path.count > 1 && !path.hasSuffix("/") }
        let name = (path as NSString).lastPathComponent
        let fileExtension = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        let hasExtension = !fileExtension.isEmpty && fileExtension.count <= 12
            && fileExtension.contains(where: \.isLetter) && !stem.isEmpty
        if path.contains("/") {
            // `src/main.swift`, `./build.sh`, `docs/README`; not `and/or` or `1/2`.
            guard !path.hasSuffix("/") else { return false }
            return hasExtension || path.hasPrefix("./") || path.hasPrefix("../")
                || path.split(separator: "/").count > 2
                || name.first?.isUppercase == true
        }
        // A bare name needs a real extension: `README.md`, not `v1.2`, `e.g` or `...`.
        return hasExtension && stem.count >= 2 && stem.contains(where: \.isLetter)
    }
}
