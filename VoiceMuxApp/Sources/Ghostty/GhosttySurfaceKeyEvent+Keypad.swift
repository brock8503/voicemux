import Foundation

extension GhosttySurfaceKeyEvent.KeyCode {
    /// The keypad's keys, by tmux's name for each without its `KP` (`5`, `Enter`, `.`), as Mac virtual key codes:
    /// the mac column of Ghostty's table (src/input/keycodes.zig, the Numpad rows). Not contiguous: 0x5A, between
    /// 7 and 8, is F20. Only the agent's send_keys presses these; a hardware keypad types text.
    static let keypad: [String: Self] = [
        "0": Self(rawValue: 0x52), "1": Self(rawValue: 0x53), "2": Self(rawValue: 0x54), "3": Self(rawValue: 0x55),
        "4": Self(rawValue: 0x56), "5": Self(rawValue: 0x57), "6": Self(rawValue: 0x58), "7": Self(rawValue: 0x59),
        "8": Self(rawValue: 0x5B), "9": Self(rawValue: 0x5C),
        ".": Self(rawValue: 0x41), "*": Self(rawValue: 0x43), "+": Self(rawValue: 0x45), "/": Self(rawValue: 0x4B),
        "-": Self(rawValue: 0x4E), "Enter": Self(rawValue: 0x4C)
    ]
}
