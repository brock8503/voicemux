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
    /// press and a release, as typed. A step that can never be sent is found before anything is, so an alias
    /// doesn't go out half done; a step the terminal refuses at the time can't be known ahead.
    @discardableResult
    func execute(steps: [AliasStep]) async -> Bool {
        var texts: [String?] = []
        for step in steps {
            switch step {
            case .text(let text): texts.append(text)
            case .control(let text):
                guard let translated = Self.aliasControlText(for: text) else { return false }
                texts.append(translated)
            case .key: texts.append(nil)
            }
        }
        for (step, text) in zip(steps, texts) {
            let sent: Bool
            if let text {
                sent = sendText(text)
            } else if case .key(let key, let modifiers) = step {
                sent = sendKeyTap(key.ghosttyKeyCode, mods: modifiers.ghosttyModifiers)
            } else {
                sent = false
            }
            guard sent else { return false }
        }
        return true
    }

    /// The text `{C-<char>}` sends. Beyond the letters and symbols Ctrl already translates, a terminal's
    /// other control codes (`?` is DEL, `/` is US, `2` to `8` are the digit row's), and a character with no
    /// control code goes as itself, as xterm does. Kept apart from `controlText`, which the shortcut editor
    /// uses to refuse characters with no control code.
    static func aliasControlText(for text: String) -> String? {
        let scalars = text.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        if let translated = GhosttyModifierState.controlScalar(for: scalar) { return String(translated) }
        switch scalar {
        case "?", "8": return "\u{7F}"
        case "/", "7": return "\u{1F}"
        case "2": return "\u{00}"
        case "3": return "\u{1B}"
        case "4": return "\u{1C}"
        case "5": return "\u{1D}"
        default: return text
        }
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
