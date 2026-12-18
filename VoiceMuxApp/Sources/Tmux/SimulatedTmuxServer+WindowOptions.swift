#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// A window's user options (`set-option -w`), where VoiceMux keeps its zoom owner and the user's pinch choice, and
// the window formats that read them back, as tmux 3.8 expands them: an empty field still prints, spaces and all.
extension SimulatedTmuxServer {
    /// `set-option [-F] -w -t @N @name value`; with `-F` tmux expands the value's format on the window first.
    mutating func setWindowOption(_ command: Command) -> Reply? {
        let words = command.words
        guard words.contains("-w"), let window = target(words, "@"), let flag = words.firstIndex(of: "-t"),
              flag + 2 < words.count, words[flag + 2].hasPrefix("@")
        else { return nil }
        guard let shown = windows.first(where: { $0.id == window }) else { return ("", "") }
        let value = unquoted(words.dropFirst(flag + 3).joined(separator: " "))
        windowOptions[window, default: [:]][words[flag + 2]] = words.contains("-F") ? expand(value, in: shown) : value
        return ("", "")
    }

    /// `display-message -p -t @N '<format>'` on a window: the zoom readback.
    func displayWindowFormat(_ command: Command) -> Reply? {
        guard command.text.contains("#{window_zoomed_flag}"), let window = target(command.words, "@"),
              let shown = windows.first(where: { $0.id == window })
        else { return nil }
        return ("", expand(quotedFormat(command.text), in: shown) + "\n")
    }

    /// `list-windows -F '<format>'` asking for zooms: the marks query, and the client's plain zoom list.
    func listWindowZooms(_ command: Command) -> Reply? {
        guard command.text.contains("#{window_zoomed_flag}") else { return nil }
        let format = quotedFormat(command.text)
        return ("", windows.map { expand(format, in: $0) + "\n" }.joined())
    }

    private func quotedFormat(_ text: String) -> String {
        guard let open = text.firstIndex(of: "'"), let close = text.lastIndex(of: "'"), open < close else { return "" }
        return String(text[text.index(after: open)..<close])
    }

    /// `format` with each `#{...}` replaced: the window's own variables, its user options, and the `?`, `||`,
    /// `&&`, `==` and `!=` the app's zoom commands decide with.
    func expand(_ format: String, in window: Window) -> String {
        var result = "", rest = Substring(format)
        while let start = rest.range(of: "#{") {
            result += rest[..<start.lowerBound]
            let body = rest[start.upperBound...]
            let end = closingBrace(of: body)
            guard end < body.endIndex else { return result + rest[start.lowerBound...] }
            result += evaluate(body[..<end], in: window)
            rest = body[body.index(after: end)...]
        }
        return result + rest
    }

    private func evaluate(_ body: Substring, in window: Window) -> String {
        let truth: (String) -> Bool = { !$0.isEmpty && $0 != "0" }
        if body.hasPrefix("?") {
            let parts = topLevelParts(body.dropFirst())
            guard parts.count == 3 else { return "" }
            return expand(String(truth(expand(String(parts[0]), in: window)) ? parts[1] : parts[2]), in: window)
        }
        for operation in ["||:", "&&:", "==:", "!=:"] where body.hasPrefix(operation) {
            let sides = topLevelParts(body.dropFirst(3)).map { expand(String($0), in: window) }
            guard sides.count == 2 else { return "" }
            let holds = switch operation {
            case "||:": truth(sides[0]) || truth(sides[1])
            case "&&:": truth(sides[0]) && truth(sides[1])
            case "==:": sides[0] == sides[1]
            default: sides[0] != sides[1]
            }
            return holds ? "1" : "0"
        }
        return variable(String(body), of: window)
    }

    private func variable(_ name: String, of window: Window) -> String {
        switch name {
        case "window_id": "@\(window.id)"
        case "window_index": "\(window.index)"
        case "window_panes": "\(window.panes.count)"
        case "window_zoomed_flag": isZoomed(window) ? "1" : "0"
        default: name.hasPrefix("@") ? windowOptions[window.id]?[name] ?? "" : ""
        }
    }

    /// The index of the `}` that closes a `#{` whose body starts `text`.
    private func closingBrace(of text: Substring) -> Substring.Index {
        var depth = 0
        for index in text.indices {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" {
                if depth == 0 { return index }
                depth -= 1
            }
        }
        return text.endIndex
    }

    /// `text` split at the commas outside any `#{...}`.
    private func topLevelParts(_ text: Substring) -> [Substring] {
        var parts: [Substring] = [], depth = 0, start = text.startIndex
        for index in text.indices {
            switch text[index] {
            case "{": depth += 1
            case "}": depth -= 1
            case "," where depth == 0:
                parts.append(text[start..<index])
                start = text.index(after: index)
            default: break
            }
        }
        return parts + [text[start...]]
    }
}
#endif
