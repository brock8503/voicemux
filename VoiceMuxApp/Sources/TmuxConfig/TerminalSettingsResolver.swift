import Foundation

enum TerminalSettingSource: Equatable, Sendable {
    case thisDevice, tmux, builtIn
}

/// Settles each setting as: this device's override, else the server's tmux value, else the built-in default.
enum TerminalSettingsResolver {
    static let bundledFontFamily = "JetBrains Mono"

    static func resolve(
        device: TerminalSettings,
        tmux: TmuxConfigScalars?,
        builtIn: TerminalSettings
    ) -> (settings: TerminalSettings, problems: [TmuxConfigProblem]) {
        // Device-only fields (toolbar, imported fonts, host keys, agent) start from the device.
        var settings = device
        var problems: [TmuxConfigProblem] = []
        let overridden = device.overriddenKeys

        func pick<T>(_ key: TerminalSettingKey, device deviceValue: T, tmux tmuxValue: T?, builtIn builtInValue: T) -> T {
            if overridden.contains(key) { return deviceValue }
            return tmuxValue ?? builtInValue
        }

        settings.theme = pick(.theme, device: device.theme, tmux: tmux?.theme, builtIn: builtIn.theme)
        settings.fontSize = pick(
            .fontSize,
            device: device.fontSize,
            tmux: tmux?.fontSize.map(points(of:)),
            builtIn: builtIn.fontSize
        )
        settings.predictsTyping = pick(
            .predictsTyping, device: device.predictsTyping, tmux: tmux?.predictsTyping, builtIn: builtIn.predictsTyping
        )
        settings.zoomMultipaneWindowsByDefault = pick(
            .zoomMultipane,
            device: device.zoomMultipaneWindowsByDefault,
            tmux: tmux?.zoomMultipane,
            builtIn: builtIn.zoomMultipaneWindowsByDefault
        )
        settings.vibratesForBellsAndAgents = pick(
            .hapticsBells,
            device: device.vibratesForBellsAndAgents,
            tmux: tmux?.hapticsBells,
            builtIn: builtIn.vibratesForBellsAndAgents
        )
        settings.vibratesForKeysAndButtons = pick(
            .hapticsKeys,
            device: device.vibratesForKeysAndButtons,
            tmux: tmux?.hapticsKeys,
            builtIn: builtIn.vibratesForKeysAndButtons
        )

        if overridden.contains(.font) {
            settings.font = device.font
        } else if let family = tmux?.fontFamily {
            if family.caseInsensitiveCompare(bundledFontFamily) == .orderedSame {
                settings.font = nil
            } else if let match = device.importedFonts.first(where: { matches($0, family) }) {
                settings.font = match
            } else {
                settings.font = builtIn.font
                problems.append(
                    TmuxConfigProblem(
                        option: "@voicemux-font",
                        code: .invalidEnum,
                        message: "Font \"\(family)\" is not on this iPhone."
                    )
                )
            }
        } else {
            settings.font = builtIn.font
        }
        return (settings, problems)
    }

    static func source(
        of key: TerminalSettingKey,
        device: TerminalSettings,
        tmux: TmuxConfigScalars?
    ) -> TerminalSettingSource {
        if device.overriddenKeys.contains(key) { return .thisDevice }
        return tmuxHasValue(for: key, in: tmux) ? .tmux : .builtIn
    }

    /// The server's value in words for the "set by tmux" line, or nil when it sets none.
    static func tmuxValueDescription(of key: TerminalSettingKey, tmux: TmuxConfigScalars?) -> String? {
        guard let tmux else { return nil }
        switch key {
        case .theme:
            return tmux.theme?.displayName
        case .font:
            return tmux.fontFamily
        case .fontSize:
            switch tmux.fontSize {
            case nil: return nil
            case .systemDefault: return "Default"
            case let .points(size):
                return size.rounded() == size ? "\(Int(size)) pt" : "\(size) pt"
            }
        case .predictsTyping:
            return onOff(tmux.predictsTyping)
        case .zoomMultipane:
            return onOff(tmux.zoomMultipane)
        case .hapticsBells:
            return onOff(tmux.hapticsBells)
        case .hapticsKeys:
            return onOff(tmux.hapticsKeys)
        }
    }

    private static func tmuxHasValue(for key: TerminalSettingKey, in tmux: TmuxConfigScalars?) -> Bool {
        tmuxValueDescription(of: key, tmux: tmux) != nil
    }

    private static func onOff(_ value: Bool?) -> String? {
        value.map { $0 ? "On" : "Off" }
    }

    /// The system default size is what a nil font size means: the app picks.
    private static func points(of size: TmuxFontSize) -> Float32? {
        switch size {
        case .systemDefault: nil
        case let .points(value): value
        }
    }

    /// Whether the tmux font `family` is neither the bundled font nor one imported on this iPhone.
    static func isMissing(_ family: String, importedFonts: [TerminalFontChoice]) -> Bool {
        family.caseInsensitiveCompare(bundledFontFamily) != .orderedSame
            && !importedFonts.contains { matches($0, family) }
    }

    private static func matches(_ font: TerminalFontChoice, _ family: String) -> Bool {
        font.familyName.caseInsensitiveCompare(family) == .orderedSame
            || font.postScriptName.caseInsensitiveCompare(family) == .orderedSame
    }
}
