import Foundation

/// Scrubs secrets from terminal output before the agent (a cloud model) sees it.
///
/// Keys stay visible so the model knows what was hidden, for example
/// `GITHUB_TOKEN=[redacted]`. The test vectors in
/// `tools/voicemux-mcp/test/redaction-vectors.json` are shared with the host MCP
/// server (`tools/voicemux-mcp/src/redact.ts`), whose tests and this app's both
/// run them, so change patterns and vectors together.
///
/// Limits: this is best effort pattern matching. A secret split across lines by
/// pane wrapping, or broken up by ANSI escape sequences, can evade the scrub.
///
/// Every regex avoids unbounded nested quantifiers so hostile output cannot
/// make scrubbing slow; assignment names are capped and classified in code.
struct AgentSecretRedactor: AgentOutputRedacting {
    static let replacement = "[redacted]"
    static let privateKeyReplacement = "[redacted private key]"

    private struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: StaticString, _ template: String, options: NSRegularExpression.Options = []) {
            self.regex = .constant(pattern: pattern, options: options)
            self.template = template
        }
    }

    /// A private key from its BEGIN line to its END line, or to the end of the text when cut off.
    private static let privateKeyBlock = Rule(
        "-----BEGIN [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----|\\z)",
        privateKeyReplacement,
        options: [.dotMatchesLineSeparators]
    ).regex

    /// A private key's END line (`-----END RSA PRIVATE KEY-----`, `-----END PGP PRIVATE KEY BLOCK-----`).
    private static let privateKeyEnd = Rule("-----END [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----", privateKeyReplacement).regex

    /// Applied in order after private keys: prefix patterns first, assignments last.
    private static let rules: [Rule] = {
        let redacted = replacement
        return [
            // Greedy up to the last "@" of the authority, so passwords may contain "@".
            Rule("(://[^\\s/:@]+:)[^\\s/]+@", "$1\(redacted)@"),
            Rule("(authorization[ \\t]*:[ \\t]*(?:bearer|basic|token)[ \\t]+)(?!\\[redacted\\])[^\\s\"']+", "$1\(redacted)", options: [.caseInsensitive]),
            Rule("\\b((?:set-)?cookie[ \\t]*:[ \\t]*)(?!\\[redacted\\])[^\\r\\n]+", "$1\(redacted)", options: [.caseInsensitive]),
            Rule("(xi-api-key[ \\t]*[:=][ \\t]*)(?!\\[redacted\\])[^\\s\"']+", "$1\(redacted)", options: [.caseInsensitive]),
            Rule("\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b", redacted),
            Rule("\\bgh[pousr]_[A-Za-z0-9]{20,}", redacted),
            Rule("\\bgithub_pat_[A-Za-z0-9_]{20,}", redacted),
            Rule("\\bglpat-[A-Za-z0-9_-]{20,}", redacted),
            Rule("\\bxox[abprs]-[A-Za-z0-9-]{10,}", redacted),
            Rule("\\b[sr]k_live_[A-Za-z0-9]{16,}", redacted),
            Rule("\\bAIza[0-9A-Za-z_-]{35}", redacted),
            Rule("\\bnpm_[A-Za-z0-9]{30,}", redacted),
            Rule("\\bsk-[A-Za-z0-9_-]{20,}", redacted),
            // An ElevenLabs key: `sk_` and 48 hex digits. A run of 32 or more is required, so snake_case names pass.
            Rule("\\bsk_[A-Za-z0-9]{32,}", redacted)
        ]
    }()

    /// A JWT (group 1), applied after `rules`. An `eyJ` that doesn't start one takes the rest of its run of token
    /// characters, left as it is: tried again from each later `eyJ` in the run (`eyJ-eyJ-…`), the search would
    /// scan the run once per `eyJ`, quadratic in its length. A later start in the run reaches the same `.` with a
    /// shorter first part, so it can't match where the first start didn't.
    private static let jwt = NSRegularExpression.constant(
        pattern: "\\beyJ(?:([A-Za-z0-9_-]{5,}+\\.[A-Za-z0-9_-]{5,}+\\.[A-Za-z0-9_-]*+)|[A-Za-z0-9_-]*+)"
    )

    /// `"name": "value"` (value may contain escaped quotes) or `"name": 123` / `true`. A bare value never
    /// starts or contains `{` or `[`, so nested objects and arrays are left for their own keys.
    private static let jsonAssignment = NSRegularExpression.constant(
        pattern: "(\"([^\"\\\\\\n]{1,64})\"\\s*:\\s*)(?:\"((?:[^\"\\\\\\n]|\\\\.)*)\"|([^\\s,{}\\[\\]\"]+))"
    )

    /// A URL query's or form body's `?name=value` or `&name=value`, applied before `assignment`: that one takes
    /// `https:` or the first `name=` as a name and the rest of the URL or body as its value, so a secret after
    /// it would never be looked at.
    private static let queryParameter = NSRegularExpression.constant(
        pattern: "([?&])([A-Za-z0-9_.-]{1,64})=([^\\s&#\"';]+)"
    )

    /// `name=value` or `name: value`. The name must start a word, so matching never restarts mid-word.
    private static let assignment = NSRegularExpression.constant(
        pattern: "(?<![A-Za-z0-9_.-])([A-Za-z0-9_.-]{1,64})([ \\t]*)([:=])([ \\t]*)(\"[^\"\\n]*\"|'[^'\\n]*'|[^\\s\"',;=][^\\s\"',;]*)"
    )

    /// Words that need no separator before them (`dbpassword`, `clientSecret`, `authToken`).
    private static let fusedWords = ["password", "passwd", "passphrase", "secret", "token", "apikey", "accesskey", "privatekey", "secretkey"]
    /// Short words that count only as a whole name or after `_` or `-` (`DB_PASS`, `x-key`).
    private static let separatedWords = ["pass", "pwd", "key"]
    /// Shell variables that are paths, not passwords.
    private static let exemptNames: Set<String> = ["PWD", "OLDPWD"]

    private static func isSecretName(_ name: String, quoted: Bool = false) -> Bool {
        if exemptNames.contains(name) { return false }
        let lower = name.lowercased()
        if quoted && lower == "pin" { return true }
        if fusedWords.contains(where: { lower.hasSuffix($0) }) { return true }
        return separatedWords.contains { word in
            lower == word || lower.hasSuffix("_" + word) || lower.hasSuffix("-" + word)
        }
    }

    /// Env-style names (no lowercase letters), the only unquoted names that may use a colon.
    private static func isEnvStyle(_ name: String) -> Bool {
        name.contains { $0.isLetter } && !name.contains { $0.isLowercase }
    }

    /// True when only indentation and an optional `- ` list dash precede `index` on its line.
    private static func startsLine(_ source: NSString, at index: Int) -> Bool {
        var i = index
        func skipBlanks() {
            while i > 0, [0x20, 0x09].contains(source.character(at: i - 1)) { i -= 1 }
        }
        skipBlanks()
        if i < index, i > 0, source.character(at: i - 1) == 0x2D {
            i -= 1
            skipBlanks()
        }
        return i == 0 || source.character(at: i - 1) == 0x0A
    }

    func scrub(_ text: String) -> String {
        var result = Self.scrubPrivateKeys(text)
        for rule in Self.rules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.regex.stringByReplacingMatches(in: result, range: range, withTemplate: rule.template)
        }
        result = Self.replace(Self.jwt, in: result) { match, _ in
            match.range(at: 1).location == NSNotFound ? nil : Self.replacement
        }
        result = Self.replace(Self.jsonAssignment, in: result) { match, source in
            let name = source.substring(with: match.range(at: 2))
            guard Self.isSecretName(name, quoted: true) else { return nil }
            let prefix = source.substring(with: match.range(at: 1))
            if match.range(at: 3).location != NSNotFound {
                guard !source.substring(with: match.range(at: 3)).hasPrefix(Self.replacement) else { return nil }
                return prefix + "\"" + Self.replacement + "\""
            }
            return prefix + Self.replacement
        }
        result = Self.replace(Self.queryParameter, in: result) { match, source in
            let name = source.substring(with: match.range(at: 2))
            guard Self.isSecretName(name), !source.substring(with: match.range(at: 3)).hasPrefix(Self.replacement)
            else { return nil }
            return source.substring(with: match.range(at: 1)) + name + "=" + Self.replacement
        }
        result = Self.replace(Self.assignment, in: result) { match, source in
            let name = source.substring(with: match.range(at: 1))
            let separator = source.substring(with: match.range(at: 3))
            guard Self.isSecretName(name) else { return nil }
            guard separator == "=" || Self.isEnvStyle(name) || Self.startsLine(source, at: match.range(at: 1).location) else {
                return nil
            }
            var value = source.substring(with: match.range(at: 5))
            var quote = ""
            if let first = value.first, first == "\"" || first == "'", value.count >= 2 {
                quote = String(first)
                value = String(value.dropFirst().dropLast())
            }
            guard !value.hasPrefix(Self.replacement) else { return nil }
            return name + source.substring(with: match.range(at: 2)) + separator
                + source.substring(with: match.range(at: 4)) + quote + Self.replacement + quote
        }
        return result
    }

    /// Replaces every private key with `privateKeyReplacement`: a whole BEGIN to END block, a block cut
    /// off at the end of the text, and an END line whose BEGIN is gone (scrolled off or cut from the
    /// head of the capture), which takes everything from the start of the text, or the end of the
    /// previous key redaction, up to and including that END line. One pass over each list of matches.
    static func scrubPrivateKeys(_ text: String) -> String {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        let blocks = privateKeyBlock.matches(in: text, range: whole).map(\.range)
        let ends = privateKeyEnd.matches(in: text, range: whole).map(\.range)
        guard !blocks.isEmpty || !ends.isEmpty else { return text }
        var redactions: [NSRange] = []
        var cursor = 0
        var nextBlock = 0
        for end in ends {
            while nextBlock < blocks.count, blocks[nextBlock].location <= end.location {
                redactions.append(blocks[nextBlock])
                cursor = NSMaxRange(blocks[nextBlock])
                nextBlock += 1
            }
            // An END inside the last block closed it.
            guard end.location >= cursor else { continue }
            redactions.append(NSRange(location: cursor, length: NSMaxRange(end) - cursor))
            cursor = NSMaxRange(end)
        }
        redactions += blocks[nextBlock...]
        let output = NSMutableString()
        var copied = 0
        for range in redactions {
            output.append(source.substring(with: NSRange(location: copied, length: range.location - copied)))
            output.append(privateKeyReplacement)
            copied = NSMaxRange(range)
        }
        output.append(source.substring(from: copied))
        return output as String
    }

    /// Replaces each match with the closure's result; nil keeps the match as is.
    private static func replace(
        _ regex: NSRegularExpression,
        in text: String,
        _ transform: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let output = NSMutableString(string: text)
        for match in matches.reversed() {
            if let replacement = transform(match, source) {
                output.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return output as String
    }
}
