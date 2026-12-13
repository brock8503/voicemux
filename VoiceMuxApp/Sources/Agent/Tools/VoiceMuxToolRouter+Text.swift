import Foundation

/// The text a router writes: approval prompts' quoting and escaping, and the unknown and unavailable tool messages.
extension VoiceMuxToolRouter {
    /// The refusal for a call to `tmux`, which the app never offers: nothing turns full control on, so it names
    /// the tools that do the same work instead of a setting.
    static let tmuxUnavailableMessage = "The tmux tool isn’t available in VoiceMux, and no setting turns it on. "
        + "Use run_command, send_keys or the window and pane tools instead."

    /// `window` for an approval prompt: its index, its name escaped and in double quotes, and its id, as
    /// `1 "x (@5)" (@2)`, so a name can't pass for an index or id.
    static func describeQuoted(_ window: AgentWindowSummary) -> String {
        [window.index.map(String.init), quoted(window.name), "(\(escapingNonPrintables(window.id)))"]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// `text` escaped by `escapingNonPrintables`, its double quotes escaped too, in double quotes.
    static func quoted(_ text: String) -> String {
        "\"" + escapingNonPrintables(text).replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `text` with backslashes doubled and every control or format character
    /// written as an escape (`\n`, `\r`, `\t`, `\u{1B}`), so a prompt shows
    /// exactly what will be sent and nothing can hide in it.
    static func escapingNonPrintables(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator:
                    out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                default:
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    static func unknownToolMessage(_ name: String, known: [String]) -> String {
        let scored = known.map { ($0, editDistance(name, $0)) }
        if let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= max(3, name.count / 3) {
            return "Unknown tool \(name). Did you mean \(best.0)?"
        }
        return "Unknown tool \(name). Available tools: \(known.joined(separator: ", "))."
    }

    /// Levenshtein distance between `a` and `b`.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[b.count]
    }
}
