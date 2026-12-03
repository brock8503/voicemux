import Foundation

@MainActor
struct ShortcutExecutor {
    let sendText: (String) -> Bool
    let sendKey: (GhosttySurfaceKeyEvent) -> Bool
    let autoSubmitBoundary: () async -> Bool

    init(
        sendText: @escaping (String) -> Bool,
        sendKey: @escaping (GhosttySurfaceKeyEvent) -> Bool,
        autoSubmitBoundary: @escaping () async -> Bool = {
            do {
                try await Task.sleep(for: .milliseconds(75))
                return true
            } catch {
                return false
            }
        }
    ) {
        self.sendText = sendText
        self.sendKey = sendKey
        self.autoSubmitBoundary = autoSubmitBoundary
    }

    @discardableResult
    func execute(_ shortcut: Shortcut) async -> Bool {
        await execute(shortcut.sequence)
    }

    @discardableResult
    func execute(_ sequence: ShortcutSequence) async -> Bool {
        switch sequence {
        case .text(let text, let submit):
            guard sendText(text) else { return false }
            guard submit else { return true }
            guard await autoSubmitBoundary() else { return false }
            return sendEnterKeyTap()

        case .control(let text):
            guard let translated = GhosttyModifierState.controlText(for: text) else {
                return false
            }
            return sendText(translated)

        case .key(let key, let modifiers):
            return sendKey(
                GhosttySurfaceKeyEvent(
                    keyCode: key.ghosttyKeyCode,
                    mods: modifiers.ghosttyModifiers
                )
            )
        }
    }

    /// Runs an alias's steps in order, stopping at the first one the terminal doesn't take. Each key is a
    /// press and a release, as typed.
    @discardableResult
    func execute(steps: [AliasStep]) async -> Bool {
        for step in steps {
            let sent = switch step {
            case .text(let text):
                sendText(text)
            case .control(let text):
                GhosttyModifierState.controlText(for: text).map(sendText) ?? false
            case .key(let key, let modifiers):
                sendKeyTap(key.ghosttyKeyCode, mods: modifiers.ghosttyModifiers)
            }
            guard sent else { return false }
        }
        return true
    }

    private func sendEnterKeyTap() -> Bool {
        sendKeyTap(.enter, mods: [])
    }

    private func sendKeyTap(_ keyCode: GhosttySurfaceKeyEvent.KeyCode, mods: GhosttySurfaceKeyEvent.Mods) -> Bool {
        guard sendKey(GhosttySurfaceKeyEvent(action: .press, keyCode: keyCode, mods: mods)) else {
            return false
        }
        _ = sendKey(GhosttySurfaceKeyEvent(action: .release, keyCode: keyCode, mods: mods))
        return true
    }
}

extension ShortcutModifiers {
    var ghosttyModifiers: GhosttySurfaceKeyEvent.Mods {
        var result: GhosttySurfaceKeyEvent.Mods = []
        if contains(.control) { result.insert(.ctrl) }
        if contains(.option) { result.insert(.alt) }
        if contains(.shift) { result.insert(.shift) }
        return result
    }
}
