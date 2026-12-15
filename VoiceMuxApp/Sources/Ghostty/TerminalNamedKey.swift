import Foundation

/// A key a tmux pane gets by its name, `send-keys -t %N End`, so tmux encodes it for the pane's own terminal. The
/// kit's encoding of Home and End (`ESC [ H`, `ESC [ F`, or `ESC O H`, `ESC O F` in application cursor mode) isn't
/// what tmux-256color panes expect (`ESC [ 1 ~`, `ESC [ 4 ~`): End in less turned on follow mode, and Home or End
/// in vim typed H or F. The keypad's keys go by name too (`KP5`), so tmux encodes them for the pane's keypad mode.
/// Every other key the kit encodes already matches, so it keeps going as bytes.
struct TerminalNamedKey: Equatable {
    /// tmux's name for the key, its modifiers first: `End`, `S-Home`, `C-M-End`.
    let tmuxName: String

    /// The key `event` presses, or nil for a key the kit encodes, a release, a composed key or one with Command
    /// held, which tmux has no name for.
    init?(_ event: GhosttySurfaceKeyEvent) {
        guard event.action != .release, !event.composing else { return nil }
        let base: String
        switch event.keyCode {
        case .home: base = "Home"
        case .end: base = "End"
        default:
            guard let keypad = Self.keypadNames[event.keyCode] else { return nil }
            base = keypad
        }
        let mods = event.mods
        guard !mods.contains(.super), !mods.contains(.superRight) else { return nil }
        var prefix = ""
        if mods.contains(.ctrl) || mods.contains(.ctrlRight) { prefix += "C-" }
        if mods.contains(.alt) || mods.contains(.altRight) { prefix += "M-" }
        if mods.contains(.shift) || mods.contains(.shiftRight) { prefix += "S-" }
        tmuxName = prefix + base
    }

    private static let keypadNames = Dictionary(
        uniqueKeysWithValues: GhosttySurfaceKeyEvent.KeyCode.keypad.map { ($0.value, "KP" + $0.key) }
    )
}

extension TerminalNamedKey {
    /// Sends `event` by name when `sink` takes named keys and it is one, otherwise as the bytes `encode` writes.
    @MainActor
    static func route(
        _ event: GhosttySurfaceKeyEvent,
        _ sink: AnyObject?,
        _ encode: (GhosttySurfaceKeyEvent) -> Bool
    ) -> Bool {
        guard let sink = sink as? any TerminalPaneNamedKeySink, let key = TerminalNamedKey(event) else {
            return encode(event)
        }
        return sink.sendNamedKey(key)
    }
}

/// A pane input path that sends `TerminalNamedKey`s by name, in order with the bytes it writes.
@MainActor
protocol TerminalPaneNamedKeySink: AnyObject {
    func sendNamedKey(_ key: TerminalNamedKey) -> Bool
    func sendNamedKeyAwaitingCommandCompletion(_ key: TerminalNamedKey) async -> Bool
}
