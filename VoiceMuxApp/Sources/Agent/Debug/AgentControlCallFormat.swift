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
        var prefix = ""
        if key.control { prefix += "C-" }
        if key.meta { prefix += "M-" }
        if key.shift { prefix += "S-" }
        let base: String
        switch key.base {
        case .character(let c): base = String(c)
        case .enter: base = "Enter"
        case .escape: base = "Escape"
        case .tab: base = "Tab"
        case .backTab: base = "BackTab"
        case .backspace: base = "Backspace"
        case .up: base = "Up"
        case .down: base = "Down"
        case .left: base = "Left"
        case .right: base = "Right"
        case .home: base = "Home"
        case .end: base = "End"
        case .pageUp: base = "PageUp"
        case .pageDown: base = "PageDown"
        case .delete: base = "Delete"
        case .insert: base = "Insert"
        case .function(let number): base = "F\(number)"
        }
        return prefix + base
    }
}
#endif
