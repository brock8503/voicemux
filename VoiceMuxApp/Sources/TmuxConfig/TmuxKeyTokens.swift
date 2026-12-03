import Foundation

/// One step of an alias's `send=`: text to type, a key to press, or a control character.
enum AliasStep: Equatable, Codable, Sendable {
    case text(String)
    case key(ShortcutKey, ShortcutModifiers)
    case control(String)
}

enum TmuxKeyTokenError: Error, Equatable {
    /// A `{...}` token that isn't one of the names below (the braces left out), or a lone `}`.
    case unknownToken(String)
    /// A `{` with no `}` after it.
    case unterminated
}

/// The brace tokens of an alias's text, the same grammar the tmux plugin's validator checks:
/// `{Enter}`, `{C-c}`, `{M-Left}`, `{S-Up}` and the rest, with `{{` and `}}` for literal braces.
/// Tokens are case-sensitive.
enum TmuxKeyTokens {
    /// The key names a token can hold alone or after `M-` or `S-`.
    static let keyNames: [String: AliasStep] = [
        "Enter": .key(.enter, []),
        "Esc": .key(.escape, []),
        "Escape": .key(.escape, []),
        "Tab": .key(.tab, []),
        "BTab": .key(.tab, .shift),
        "BSpace": .key(.backspace, []),
        "DC": .key(.delete, []),
        "Up": .key(.arrowUp, []),
        "Down": .key(.arrowDown, []),
        "Left": .key(.arrowLeft, []),
        "Right": .key(.arrowRight, []),
        "Home": .key(.home, []),
        "End": .key(.end, []),
        "PgUp": .key(.pageUp, []),
        "PPage": .key(.pageUp, []),
        "PgDn": .key(.pageDown, []),
        "NPage": .key(.pageDown, []),
        "Space": .text(" "),
    ]

    static func parse(_ s: String) throws(TmuxKeyTokenError) -> [AliasStep] {
        var steps: [AliasStep] = []
        var text = ""
        func append(_ step: AliasStep) {
            if case .text(let more) = step {
                text += more
                return
            }
            if !text.isEmpty { steps.append(.text(text)) }
            text = ""
            steps.append(step)
        }

        var index = s.startIndex
        while index < s.endIndex {
            let character = s[index]
            let next = s.index(after: index)
            if character == "}" {
                guard next < s.endIndex, s[next] == "}" else { throw .unknownToken("}") }
                text.append("}")
                index = s.index(after: next)
            } else if character == "{" {
                if next < s.endIndex, s[next] == "{" {
                    text.append("{")
                    index = s.index(after: next)
                    continue
                }
                guard let close = s[next...].firstIndex(of: "}") else { throw .unterminated }
                append(try step(for: String(s[next..<close])))
                index = s.index(after: close)
            } else {
                text.append(character)
                index = next
            }
        }
        if !text.isEmpty { steps.append(.text(text)) }
        return steps
    }

    private static func step(for token: String) throws(TmuxKeyTokenError) -> AliasStep {
        if let step = keyNames[token] { return step }
        if let rest = token.dropPrefix("C-") {
            if rest == "Space" { return .control(" ") }
            guard isPrintableASCII(rest) else { throw .unknownToken(token) }
            return .control(rest)
        }
        if let rest = token.dropPrefix("M-") {
            // A terminal reads Meta on a character as Escape before it.
            if isPrintableASCII(rest) { return .text("\u{1B}" + rest) }
            switch keyNames[rest] {
            case .key(let key, let modifiers): return .key(key, modifiers.union(.option))
            case .text(let text): return .text("\u{1B}" + text)
            case .control, nil: throw .unknownToken(token)
            }
        }
        if let rest = token.dropPrefix("S-") {
            switch keyNames[rest] {
            case .key(let key, let modifiers): return .key(key, modifiers.union(.shift))
            case .text(let text): return .text(text)
            case .control, nil: throw .unknownToken(token)
            }
        }
        throw .unknownToken(token)
    }

    /// Exactly one character from `!` to `~`.
    private static func isPrintableASCII(_ s: String) -> Bool {
        guard s.unicodeScalars.count == 1, let scalar = s.unicodeScalars.first else { return false }
        return (33...126).contains(scalar.value)
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
