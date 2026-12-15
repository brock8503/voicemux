#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

extension SimulatedTmuxServer {
    /// The bytes tmux writes a tmux-256color pane for `send-keys -t %<pane> <Name>`, for the keys the app sends by
    /// name: `Home` and `End`, with their `C-`, `M-` and `S-` modifiers. Nil for any other key or a quoted word.
    static func namedKeyInput(in words: [String]) -> Data? {
        guard words.first == "send-keys", !words.contains("-H") else { return nil }
        var names: [String] = []
        var index = 1
        while index < words.count {
            let word = words[index]
            if word == "-t" {
                index += 2
                continue
            }
            if !word.hasPrefix("-") { names.append(word) }
            index += 1
        }
        guard !names.isEmpty else { return nil }
        var bytes = Data()
        for name in names {
            guard let encoded = encodedNamedKey(name) else { return nil }
            bytes.append(encoded)
        }
        return bytes
    }

    /// `Home` is `ESC [ 1 ~` and `End` `ESC [ 4 ~`, as tmux-256color's khome and kend say; a modified one is xterm's
    /// `ESC [ 1 ; <1 + shift + 2 alt + 4 ctrl> H` (or `F`), as tmux writes it.
    private static func encodedNamedKey(_ name: String) -> Data? {
        var rest = Substring(name)
        var modifier = 0
        while rest.count > 2, rest.dropFirst().hasPrefix("-") {
            switch rest.first {
            case "S": modifier |= 1
            case "M": modifier |= 2
            case "C": modifier |= 4
            default: return nil
            }
            rest = rest.dropFirst(2)
        }
        let final: String
        let plain: String
        switch rest {
        case "Home": (final, plain) = ("H", "1")
        case "End": (final, plain) = ("F", "4")
        default: return nil
        }
        let sequence = modifier == 0 ? "\u{1B}[\(plain)~" : "\u{1B}[1;\(modifier + 1)\(final)"
        return Data(sequence.utf8)
    }
}
#endif
