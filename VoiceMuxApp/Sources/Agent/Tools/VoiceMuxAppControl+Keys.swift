import Foundation

/// The keys the agent's tools press, and what each one sends.
extension VoiceMuxAppControl {
    /// Ctrl+E then Ctrl+U: to the end of the line, then delete back to its start, which clears the
    /// line a shell prompt holds wherever the cursor was.
    static let clearLine = "\u{05}\u{15}"
    static let enterPress = GhosttySurfaceKeyEvent(action: .press, keyCode: .enter)
    static let enterRelease = GhosttySurfaceKeyEvent(action: .release, keyCode: .enter)

    enum KeyInput: Equatable {
        case text(String)
        case key(GhosttySurfaceKeyEvent)
    }

    /// What `key` sends, as `ShortcutExecutor` sends a shortcut: a character is typed (a control
    /// character for `C-`, after Escape for `M-`), a named key is a key event with its modifiers.
    static func input(for key: AgentKey) throws -> KeyInput {
        let code: GhosttySurfaceKeyEvent.KeyCode
        switch key.base {
        case .character(let character):
            return .text(try typedText(character, for: key))
        case .function(let number):
            guard (1...12).contains(number) else { throw AgentControlError.failed("F\(number) isn't a key.") }
            code = GhosttySurfaceKeyEvent.KeyCode.functionKeys[number - 1]
        case .keypad(let name):
            guard let keypad = GhosttySurfaceKeyEvent.KeyCode.keypad[name] else {
                throw AgentControlError.failed("KP\(name) isn't a key.")
            }
            code = keypad
        default:
            guard let named = namedKeyCodes.first(where: { $0.base == key.base }) else {
                throw AgentControlError.failed("\(key.base) isn't a key.")
            }
            code = named.code
        }
        return .key(GhosttySurfaceKeyEvent(action: .press, keyCode: code, mods: modifiers(of: key)))
    }

    /// The key code each named key sends. Back-tab is Tab with Shift (see `modifiers(of:)`).
    private static let namedKeyCodes: [(base: AgentKey.Base, code: GhosttySurfaceKeyEvent.KeyCode)] = [
        (.enter, .enter), (.escape, .escape), (.tab, .tab), (.backTab, .tab), (.backspace, .backspace),
        (.up, .arrowUp), (.down, .arrowDown), (.left, .arrowLeft), (.right, .arrowRight),
        (.home, .home), (.end, .end), (.pageUp, .pageUp), (.pageDown, .pageDown),
        (.delete, .delete), (.insert, .insert)
    ]

    private static func modifiers(of key: AgentKey) -> GhosttySurfaceKeyEvent.Mods {
        var mods: GhosttySurfaceKeyEvent.Mods = []
        if key.control { mods.insert(.ctrl) }
        if key.meta { mods.insert(.alt) }
        if key.shift || key.base == .backTab { mods.insert(.shift) }
        return mods
    }

    /// A character as typed: its control character for `C-`, after Escape for `M-`.
    private static func typedText(_ character: Character, for key: AgentKey) throws -> String {
        var text = String(character)
        if key.control {
            guard let control = GhosttyModifierState.controlText(for: text) else {
                throw AgentControlError.failed("C-\(character) has no control character.")
            }
            text = control
        }
        return key.meta ? "\u{1B}" + text : text
    }

    static func release(_ event: GhosttySurfaceKeyEvent) -> GhosttySurfaceKeyEvent {
        GhosttySurfaceKeyEvent(action: .release, keyCode: event.keyCode, mods: event.mods)
    }
}
