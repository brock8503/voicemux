#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// How an app-control call is written down, shared by `FakeVoiceMuxAppControl` and `RecordingVoiceMuxAppControl`
/// so the two can't drift. See `FakeVoiceMuxAppControl` for the format's description.
enum AgentControlCallFormat {
    /// Keeps a call on one line by writing newlines and carriage returns as `\n` and `\r`.
    static func line(_ call: String) -> String {
        call.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
    }

    /// The keys of a `sendKeys` call, one token per key, separated by a space.
    static func keys(_ keys: [AgentKey]) -> String {
        keys.map(describe).joined(separator: " ")
    }

    static func describe(_ key: AgentKey) -> String {
        let base: String
        switch key.base {
        case .character(let character): base = String(character)
        case .function(let number): base = "F\(number)"
        default: base = namedKeys.first { $0.base == key.base }?.name ?? "\(key.base)"
        }
        return modifierPrefix(key) + base
    }

    /// `C-`, `M-` and `S-`, in that order, for the modifiers `key` holds.
    private static func modifierPrefix(_ key: AgentKey) -> String {
        (key.control ? "C-" : "") + (key.meta ? "M-" : "") + (key.shift ? "S-" : "")
    }

    private static let namedKeys: [(base: AgentKey.Base, name: String)] = [
        (.enter, "Enter"), (.escape, "Escape"), (.tab, "Tab"), (.backTab, "BackTab"), (.backspace, "Backspace"),
        (.up, "Up"), (.down, "Down"), (.left, "Left"), (.right, "Right"), (.home, "Home"), (.end, "End"),
        (.pageUp, "PageUp"), (.pageDown, "PageDown"), (.delete, "Delete"), (.insert, "Insert")
    ]
}
#endif
