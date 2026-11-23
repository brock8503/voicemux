import Foundation

/// Scrubs secrets from terminal output before the agent (a cloud model) sees it.
///
/// Keys stay visible so the model knows what was hidden, for example
/// `GITHUB_TOKEN=[redacted]`. The test vectors in
/// `RemuxAppTests/Agent/Fixtures/redaction-vectors.json` are shared with the
/// host MCP server, so change patterns and vectors together.
struct AgentSecretRedactor: AgentOutputRedacting {
    static let replacement = "[redacted]"
    static let privateKeyReplacement = "[redacted private key]"

    private struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String, options: NSRegularExpression.Options = []) {
            // Patterns are literals in this file; a bad one is a programmer error.
            // swiftlint:disable:next force_try
            self.regex = try! NSRegularExpression(pattern: pattern, options: options)
            self.template = template
        }
    }

    /// Words that mark an assignment's value as secret.
    private static let secretWords = "password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|[_-]key"

    /// Applied in order: whole-block and prefix patterns first, generic assignments last.
    private static let rules: [Rule] = {
        let redacted = replacement
        return [
            Rule(
                "-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\\z)",
                privateKeyReplacement,
                options: [.dotMatchesLineSeparators]
            ),
            Rule("(://[^\\s/:@]+:)[^\\s/@]+@", "$1\(redacted)@"),
            Rule("(authorization\\s*:\\s*(?:bearer|basic|token)\\s+)(?!\\[redacted\\])\\S+", "$1\(redacted)", options: [.caseInsensitive]),
            Rule("(xi-api-key\\s*[:=]\\s*)(?!\\[redacted\\])[^\\s\"']+", "$1\(redacted)", options: [.caseInsensitive]),
            Rule("\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b", redacted),
            Rule("\\bgh[pousr]_[A-Za-z0-9]{20,}", redacted),
            Rule("\\bgithub_pat_[A-Za-z0-9_]{20,}", redacted),
            Rule("\\bglpat-[A-Za-z0-9_-]{20,}", redacted),
            Rule("\\bxox[abprs]-[A-Za-z0-9-]{10,}", redacted),
            Rule("\\b[sr]k_live_[A-Za-z0-9]{16,}", redacted),
            Rule("\\bAIza[0-9A-Za-z_-]{35}", redacted),
            Rule("\\bnpm_[A-Za-z0-9]{30,}", redacted),
            Rule("\\bsk-[A-Za-z0-9_-]{20,}", redacted),
            Rule("\\beyJ[A-Za-z0-9_-]{5,}\\.[A-Za-z0-9_-]{5,}\\.[A-Za-z0-9_-]*", redacted),
            // JSON: "api_key": "value"
            Rule(
                "(\"[A-Za-z0-9_.-]*(?:\(secretWords))[A-Za-z0-9_.-]*\"\\s*:\\s*\")(?!\\[redacted\\])[^\"]*(\")",
                "$1\(redacted)$2",
                options: [.caseInsensitive]
            ),
            // key=value and key: value
            Rule(
                "\\b([A-Za-z0-9_.-]*(?:\(secretWords))[A-Za-z0-9_.-]*\\s*[:=]\\s*)(?![\"']?\\[redacted\\])(\"[^\"\\n]*\"|'[^'\\n]*'|[^\\s\"',;]+)",
                "$1\(redacted)",
                options: [.caseInsensitive]
            ),
        ]
    }()

    func scrub(_ text: String) -> String {
        var result = text
        for rule in Self.rules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.regex.stringByReplacingMatches(in: result, range: range, withTemplate: rule.template)
        }
        return result
    }
}
