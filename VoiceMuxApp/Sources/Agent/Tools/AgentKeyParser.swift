import Foundation

/// Reads the tmux key names the agent sends with `send_keys`.
///
/// Accepts modifier prefixes `C-`, `M-` and `S-` in any order and case (and
/// `^x` for `C-x`), then a named key (case-insensitive, as tmux matches them)
/// (DC/Delete, IC/Insert, F1 to F12 and the keypad's KP0 to KP9, KP/ KP* KP- KP+ KP. KPEnter included) or a single
/// printable character. tmux has no F13 or higher.
enum AgentKeyParser {
    private static let named: [String: AgentKey.Base] = [
        "enter": .enter, "escape": .escape, "tab": .tab, "btab": .backTab, "bspace": .backspace,
        "up": .up, "down": .down, "left": .left, "right": .right, "home": .home, "end": .end,
        "pageup": .pageUp, "pgup": .pageUp, "ppage": .pageUp,
        "pagedown": .pageDown, "pgdn": .pageDown, "npage": .pageDown,
        "space": .character(" "),
        "dc": .delete, "delete": .delete, "ic": .insert, "insert": .insert,
    ]

    static func parse(_ name: String) throws -> AgentKey {
        var key = AgentKey(base: .enter, control: false, meta: false, shift: false)
        var rest = Substring(name)
        while rest.count > 2, rest.dropFirst().first == "-", let modifier = rest.first?.uppercased() {
            switch modifier {
            case "C": key.control = true
            case "M": key.meta = true
            case "S": key.shift = true
            default: break
            }
            guard "CMS".contains(modifier) else { break }
            rest = rest.dropFirst(2)
        }
        if rest.count == 2, rest.first == "^" {
            key.control = true
            rest = rest.dropFirst()
        }
        if let base = base(rest) {
            key.base = base
            return key
        }
        throw AgentToolArgumentError.invalid(
            "keys",
            message: "Unknown key \(name) in keys; nothing was sent. "
                + "Use tmux key names such as Enter, Escape, Tab, Up, C-c, or a single character."
        )
    }

    /// The key `rest` names once its modifiers are read, or nil for a name tmux doesn't have.
    private static func base(_ rest: Substring) -> AgentKey.Base? {
        if let base = named[rest.lowercased()] { return base }
        if let number = functionNumber(rest), (1...12).contains(number) { return .function(number) }
        if rest.count > 2, rest.prefix(2).uppercased() == "KP" {
            let suffix = String(rest.dropFirst(2))
            let keypad = suffix.caseInsensitiveCompare("Enter") == .orderedSame ? "Enter" : suffix
            if GhosttySurfaceKeyEvent.KeyCode.keypad[keypad] != nil { return .keypad(keypad) }
        }
        if rest.count == 1, let character = rest.first,
           !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return .character(character)
        }
        return nil
    }

    /// N for `FN` written with digits only, any N.
    private static func functionNumber(_ rest: Substring) -> Int? {
        guard rest.count >= 2, rest.first?.uppercased() == "F",
              rest.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(rest.dropFirst())
    }
}
