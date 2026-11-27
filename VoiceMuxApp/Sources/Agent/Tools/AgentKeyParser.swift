import Foundation

/// Reads the tmux key names the agent sends with `send_keys`.
///
/// Accepts modifier prefixes `C-`, `M-` and `S-` in any order and case (and
/// `^x` for `C-x`), then a named key (case-insensitive, as tmux matches them)
/// (DC/Delete, IC/Insert and F1 to F12 included) or a single printable character.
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
        if let base = named[rest.lowercased()] {
            key.base = base
            return key
        }
        if rest.count >= 2, rest.first?.uppercased() == "F", rest.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(rest.dropFirst()), (1...12).contains(number) {
            key.base = .function(number)
            return key
        }
        if rest.count == 1, let character = rest.first, !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            key.base = .character(character)
            return key
        }
        throw AgentToolArgumentError.invalid(
            "keys",
            message: "Unknown key \(name) in keys. Use tmux key names such as Enter, Escape, Tab, Up, C-c, or a single character."
        )
    }
}
