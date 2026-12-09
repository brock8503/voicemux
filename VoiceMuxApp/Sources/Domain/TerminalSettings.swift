import Foundation
import UIKit

/// A font the user imported for the terminal and VoiceMux's UI.
struct TerminalFontChoice: Hashable, Codable, Sendable {
    let postScriptName: String
    let familyName: String
    let fileName: String

    /// Whether the face is registered in this process, so it can be drawn.
    var isAvailable: Bool { UIFont(name: postScriptName, size: 12) != nil }
}

enum TerminalTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case ghosttyDefault
    case voicemuxDark
    case voicemuxLight
    case dracula

    var id: String { rawValue }

    var displayName: String {
        switch self {
        // Ghostty's built-in scheme, as the theme catalogues name it. The raw value stays `ghosttyDefault`, so
        // saved settings still decode.
        case .ghosttyDefault:
            "Ghostty Default Style Dark"
        case .voicemuxDark:
            "Catppuccin Mocha"
        case .voicemuxLight:
            "Catppuccin Latte"
        case .dracula:
            "Dracula"
        }
    }

    var pickerTitle: String {
        switch self {
        case .ghosttyDefault:
            "Ghostty"
        case .voicemuxDark:
            "Mocha"
        case .voicemuxLight:
            "Latte"
        case .dracula:
            "Dracula"
        }
    }

    var ghosttyConfigLines: [String] {
        switch self {
        case .ghosttyDefault:
            []
        case .voicemuxDark:
            [
                // Palette inline: the app bundles no Ghostty theme resources
                // for "theme = …" to resolve against.
                "palette = 0=#45475a",
                "palette = 1=#f38ba8",
                "palette = 2=#a6e3a1",
                "palette = 3=#f9e2af",
                "palette = 4=#89b4fa",
                "palette = 5=#f5c2e7",
                "palette = 6=#94e2d5",
                "palette = 7=#a6adc8",
                "palette = 8=#585b70",
                "palette = 9=#f38ba8",
                "palette = 10=#a6e3a1",
                "palette = 11=#f9e2af",
                "palette = 12=#89b4fa",
                "palette = 13=#f5c2e7",
                "palette = 14=#94e2d5",
                "palette = 15=#bac2de",
                "background = #1e1e2e",
                "foreground = #cdd6f4",
                "cursor-color = #f5e0dc",
                "cursor-text = #11111b",
                "selection-background = #353749",
                "selection-foreground = #cdd6f4",
                "split-divider-color = #313244",
            ]
        case .voicemuxLight:
            [
                "palette = 0=#5c5f77",
                "palette = 1=#d20f39",
                "palette = 2=#40a02b",
                "palette = 3=#df8e1d",
                "palette = 4=#1e66f5",
                "palette = 5=#ea76cb",
                "palette = 6=#179299",
                "palette = 7=#acb0be",
                "palette = 8=#6c6f85",
                "palette = 9=#d20f39",
                "palette = 10=#40a02b",
                "palette = 11=#df8e1d",
                "palette = 12=#1e66f5",
                "palette = 13=#ea76cb",
                "palette = 14=#179299",
                "palette = 15=#bcc0cc",
                "background = #eff1f5",
                "foreground = #4c4f69",
                "cursor-color = #dc8a78",
                "cursor-text = #eff1f5",
                "selection-background = #d8dae1",
                "selection-foreground = #4c4f69",
                "split-divider-color = #ccd0da",
            ]
        case .dracula:
            [
                // Matches the Dracula palette in the dotfiles' termux/iTerm config.
                "palette = 0=#000000",
                "palette = 1=#ff5555",
                "palette = 2=#50fa7b",
                "palette = 3=#f1fa8c",
                "palette = 4=#caa9fa",
                "palette = 5=#ff79c6",
                "palette = 6=#8be9fd",
                "palette = 7=#bfbfbf",
                "palette = 8=#4d4d4d",
                "palette = 9=#ff6e67",
                "palette = 10=#5af78e",
                "palette = 11=#f4f99d",
                "palette = 12=#caa9fa",
                "palette = 13=#ff92d0",
                "palette = 14=#9aedfe",
                "palette = 15=#e6e6e6",
                "background = #282a36",
                "foreground = #f8f8f2",
                "cursor-color = #f8f8f2",
                "cursor-text = #282a36",
                "selection-background = #44475a",
                "selection-foreground = #f8f8f2",
                "split-divider-color = #44475a",
            ]
        }
    }

    /// Background color the terminal renders against, mirrored by Ghostty UI
    /// chrome so surfaces can blend into the terminal area during keyboard
    /// transitions. Values must stay in sync with `ghosttyConfigLines` and with
    /// Ghostty's own default for `.ghosttyDefault`, sourced from
    /// `src/config/Config.zig`.
    var terminalBackgroundHex: UInt32 {
        switch self {
        case .ghosttyDefault:
            0x282C34
        case .voicemuxDark:
            0x1E1E2E
        case .voicemuxLight:
            0xEFF1F5
        case .dracula:
            0x282A36
        }
    }

    /// Foreground color the terminal renders text with. Values must stay in sync
    /// with `ghosttyConfigLines` and Ghostty's own default for `.ghosttyDefault`.
    /// The app's native chrome derives its tints from this and the background.
    var terminalForegroundHex: UInt32 {
        switch self {
        case .ghosttyDefault:
            0xFFFFFF
        case .voicemuxDark:
            0xCDD6F4
        case .voicemuxLight:
            0x4C4F69
        case .dracula:
            0xF8F8F2
        }
    }

    /// A surface raised off the terminal, for the preview drawer: the background moved toward the text, 7% in a
    /// dark theme (lighter) and 4% in a light one (darker), so it reads as part of the theme but not as more
    /// terminal.
    var drawerSurfaceHex: UInt32 {
        Self.mix(terminalBackgroundHex, toward: terminalForegroundHex, by: isLight ? 0.04 : 0.07)
    }

    /// The hairlines on the drawer's edge and under its header: the text at low strength over the surface.
    var drawerHairlineHex: UInt32 {
        Self.mix(drawerSurfaceHex, toward: terminalForegroundHex, by: isLight ? 0.14 : 0.16)
    }

    static func mix(_ from: UInt32, toward to: UInt32, by fraction: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let a = Double((from >> shift) & 0xFF), b = Double((to >> shift) & 0xFF)
            return UInt32((a + (b - a) * fraction).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    /// The app's accent in this theme: its ANSI blue (Dracula's purple), the colour the agent wears too.
    var accentHex: UInt32 { paletteHex(4) }

    /// Whether the theme is light, as a terminal tells programs its colour scheme.
    var isLight: Bool {
        switch self {
        case .ghosttyDefault, .voicemuxDark, .dracula:
            false
        case .voicemuxLight:
            true
        }
    }

    /// Neutral separator used by VoiceMux's phone-sized composite. These colors
    /// deliberately have more contrast than Ghostty's desktop split divider
    /// because a one-pixel line otherwise disappears at mobile scale.
    var terminalCompositeSeparatorHex: UInt32 {
        switch self {
        case .ghosttyDefault:
            0x4F5259
        case .voicemuxDark:
            0x3E3F52
        case .voicemuxLight:
            0xD2D4DC
        case .dracula:
            0x4D5068
        }
    }
}

enum TerminalToolbarKey: String, CaseIterable, Codable, Sendable {
    case control
    case shift
    case alt
    case escape
    case tab
    case shiftTab
    case enter
    case backspace
    case delete
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case home
    case end
    case pageUp
    case pageDown
    /// Opens the focused pane's shell history as a menu, in the alias menus' style; sends nothing itself.
    case history

    /// Control, Shift and Alt, which apply to the next key instead of sending anything.
    static let modifierKeys = allCases.filter { $0.modifier != nil }
    /// The keys that send themselves.
    static let sendingKeys = allCases.filter { $0.modifier == nil }

    var settingsTitle: String {
        switch self {
        case .control:
            "Control"
        case .shift:
            "Shift"
        case .alt:
            "Alt"
        case .escape:
            "Escape"
        case .tab:
            "Tab"
        case .shiftTab:
            "Shift-Tab"
        case .enter:
            "Enter"
        case .backspace:
            "Backspace"
        case .delete:
            "Delete"
        case .arrowUp:
            "Up Arrow"
        case .arrowDown:
            "Down Arrow"
        case .arrowLeft:
            "Left Arrow"
        case .arrowRight:
            "Right Arrow"
        case .home:
            "Home"
        case .end:
            "End"
        case .pageUp:
            "Page Up"
        case .pageDown:
            "Page Down"
        case .history:
            "Shell History"
        }
    }

    var toolbarTitle: String {
        switch self {
        case .control:
            "ctrl"
        case .shift:
            "shift"
        case .alt:
            "alt"
        case .escape:
            "esc"
        case .tab:
            "tab"
        case .shiftTab:
            "⇧tab"
        case .enter:
            "enter"
        case .backspace:
            "⌫"
        case .delete:
            "del"
        case .arrowUp:
            "↑"
        case .arrowDown:
            "↓"
        case .arrowLeft:
            "←"
        case .arrowRight:
            "→"
        case .home:
            "home"
        case .end:
            "end"
        case .pageUp:
            "pgup"
        case .pageDown:
            "pgdn"
        case .history:
            "hist"
        }
    }

    /// The modifier this key arms for the next key, or nil for a key that sends itself.
    var modifier: ShortcutModifiers? {
        switch self {
        case .control:
            .control
        case .shift:
            .shift
        case .alt:
            .option
        default:
            nil
        }
    }

    /// The key this sends, or nil for a modifier.
    var shortcutKey: ShortcutKey? {
        switch self {
        case .control, .shift, .alt, .history:
            nil
        case .shiftTab:
            .tab
        default:
            ShortcutKey(rawValue: rawValue)
        }
    }

    /// The modifiers this key always sends with `shortcutKey`.
    var shortcutModifiers: ShortcutModifiers {
        self == .shiftTab ? .shift : []
    }
}

/// The toolbar's keys in order. The toolbar shows as many as fit at a time and pages through the rest. Never empty.
struct TerminalToolbarKeys: Equatable, Codable, Sendable {
    static let `default` = Self([.control, .escape, .alt, .shift, .tab, .history])
    /// The default before shell history joined it, in Shift-Tab's place: settings saved with it unchanged take the
    /// new one. Shift-Tab can still be added.
    private static let defaultBeforeHistory: [TerminalToolbarKey] = [.control, .escape, .tab, .shiftTab, .shift, .alt]

    /// How many keys the settings' summary row names before it counts the rest.
    static let compactSummaryCount = 3

    private(set) var values: [TerminalToolbarKey]

    init(_ values: [TerminalToolbarKey]) {
        self.values = values.isEmpty ? Self.default.values : values
    }

    init(first: TerminalToolbarKey, second: TerminalToolbarKey, third: TerminalToolbarKey) {
        self.init([first, second, third])
    }

    var count: Int { values.count }

    subscript(index: Int) -> TerminalToolbarKey {
        get { values[index] }
        set { values[index] = newValue }
    }

    mutating func append(_ key: TerminalToolbarKey) {
        values.append(key)
    }

    /// Leaves the last key: the toolbar always has one.
    mutating func remove(atOffsets offsets: IndexSet) {
        let remaining = values.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        guard !remaining.isEmpty else { return }
        values = remaining
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { values[$0] }
        var rest = values.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: min(max(insertAt, 0), rest.count))
        values = rest
    }

    var summary: String {
        values.map(\.settingsTitle).joined(separator: ", ")
    }

    /// The first few keys, and how many more follow.
    var compactSummary: String {
        let shown = values.prefix(Self.compactSummaryCount).map(\.toolbarTitle).joined(separator: " · ")
        let more = values.count - Self.compactSummaryCount
        return more > 0 ? "\(shown) +\(more)" : shown
    }

    /// The modifiers some key on the toolbar can arm.
    var modifiers: ShortcutModifiers {
        values.reduce(into: []) { modifiers, key in
            if let modifier = key.modifier {
                modifiers.formUnion(modifier)
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case keys
        case pages
    }

    /// Reads the list, then the pages of three it replaced, then the single page before those, which gains the
    /// default second page's keys. A key this build doesn't know is left out of a list; a page holding one is left
    /// out whole, as those builds did.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.keys) {
            let keys = try container.decode([DecodedKey].self, forKey: .keys).compactMap(\.key)
            self.init(keys == Self.defaultBeforeHistory ? Self.default.values : keys)
        } else if container.contains(.pages) {
            let pages = try container.decode([DecodedPage].self, forKey: .pages).compactMap(\.keys)
            self.init(pages.flatMap { $0 })
        } else {
            let first = try LegacyPage(from: decoder)
            self.init(first.keys + Self.default.values.dropFirst(3))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(values, forKey: .keys)
    }

    private struct DecodedKey: Decodable {
        let key: TerminalToolbarKey?

        init(from decoder: Decoder) throws {
            key = try? TerminalToolbarKey(from: decoder)
        }
    }

    private struct DecodedPage: Decodable {
        let keys: [TerminalToolbarKey]?

        init(from decoder: Decoder) throws {
            keys = (try? LegacyPage(from: decoder))?.keys
        }
    }

    /// Three keys, as settings saved them before the list.
    private struct LegacyPage: Decodable {
        let first: TerminalToolbarKey
        let second: TerminalToolbarKey
        let third: TerminalToolbarKey

        var keys: [TerminalToolbarKey] { [first, second, third] }
    }
}

/// An item this device adds to a toolbar or composer row: a built-in key or one of its shortcuts.
enum DeviceInputItem: Equatable, Codable, Sendable {
    case key(TerminalToolbarKey)
    case shortcut(UUID)
}

/// A setting a server's tmux options can set and this device can override.
enum TerminalSettingKey: String, Codable, CaseIterable, Sendable {
    case theme, font, fontSize, predictsTyping, zoomMultipane, hapticsBells, hapticsKeys
}

struct TerminalSettings: Equatable, Codable, Sendable {
    static let minimumFontSize: Float32 = 5
    static let maximumFontSize: Float32 = 24
    static let defaultExplicitFontSize: Float32 = 10
    static let `default` = TerminalSettings(fontSize: nil, theme: .dracula)

    var fontSize: Float32?
    var theme: TerminalTheme

    /// Opt-in to the legacy `ssh-rsa` host-key algorithm, which uses SHA-1
    /// signatures.
    /// Defaults to `false` when absent from persisted settings.
    var allowInsecureRSAHostKeys: Bool

    /// The zoom state applied to multipane windows when a VoiceMux session starts
    /// or this global preference changes.
    var zoomMultipaneWindowsByDefault: Bool

    /// Draw typed characters before tmux echoes them back, on a connection slow enough to feel it.
    /// Defaults to `true`, also when absent from persisted settings.
    var predictsTyping: Bool

    /// The configurable key pages shown on the leading side of the terminal
    /// toolbar. The first key of each page owns the long-press shortcut-palette gesture.
    var toolbarKeys: TerminalToolbarKeys

    /// Vibrate when a program rings the bell, or an agent needs the user or finishes.
    var vibratesForBellsAndAgents: Bool

    /// Vibrate when the user presses toolbar keys and VoiceMux's buttons.
    var vibratesForKeysAndButtons: Bool

    /// The typeface for the terminal and VoiceMux's UI; nil is the bundled JetBrains Mono.
    var font: TerminalFontChoice?

    /// Let the agent type and run commands without asking, from the start of each conversation. Defaults to
    /// `false`, also when absent from persisted settings.
    var agentTypesFreely: Bool

    /// Fonts the user imported, in import order.
    var importedFonts: [TerminalFontChoice]

    /// Keep the screen from dimming and locking while VoiceMux is in front. Defaults to `false`, also when
    /// absent from persisted settings.
    var keepsScreenOn: Bool

    /// A pinch on the terminal changes its font size (`fontSize`) instead of zooming panes in and out; panes then
    /// zoom from the menu only. Only this device has it. Defaults to `false`, also when absent from persisted
    /// settings.
    var pinchResizesText: Bool

    /// The terminal's own font size from a pinch (`pinchResizesText`), apart from `fontSize`: the app's text and
    /// Settings' Font size don't follow it. Only this device has it. Changing Font size in Settings, or turning
    /// `pinchResizesText` off, clears it. Absent from persisted settings, it is nil.
    var pinchedFontSize: Float32? {
        didSet { pinchedFontSize = Self.normalizedFontSize(pinchedFontSize) }
    }

    /// The font size the terminal draws at: a pinch's while `pinchResizesText` is on, else Settings' `fontSize`
    /// (nil, the default size).
    var terminalFontSize: Float32? {
        pinchResizesText ? pinchedFontSize ?? fontSize : fontSize
    }

    /// These settings as the terminal draws them: `fontSize` is `terminalFontSize`. Only the terminal's runtime
    /// takes them; the app's text and Settings go on with `fontSize`.
    var drawnInTerminal: TerminalSettings {
        var drawn = self
        drawn.fontSize = terminalFontSize
        return drawn
    }

    /// How many of the shell's recent commands the history key and the palette list, within
    /// `shellHistoryLimits`. Only this device has it. Defaults to `ShellHistory.defaultLimit`, also when absent
    /// from persisted settings.
    var shellHistoryLimit: Int {
        didSet { shellHistoryLimit = Self.clampedShellHistoryLimit(shellHistoryLimit) }
    }

    static let shellHistoryLimits = 10...200

    /// How much taller than the rows the screen shows tmux's screen is (`TmuxClientSizePolicy`), within
    /// `TmuxClientSizePolicy.factorRange`; 1 is the screen's own size. Only this device has it. Defaults to
    /// `TmuxClientSizePolicy.defaultFactor`, also when absent from persisted settings.
    var tallScreenFactor: Double {
        didSet { tallScreenFactor = Self.clampedTallScreenFactor(tallScreenFactor) }
    }
    static let shellHistoryLimitStep = 10

    /// Whether tmux's screen is taller than the rows the screen shows (the Settings "Tall terminal" switch); off,
    /// tmux gets the screen's own rows. Only this device has it. Defaults to `true`, also when absent from persisted
    /// settings.
    var usesTallTerminal: Bool

    /// How wide tmux's screen is, as a percent of the screen's width, within `terminalWidthPercentRange` and in
    /// steps of `terminalWidthPercentStep`; 100 is the screen's own width. Only this device has it. Defaults to
    /// 100, also when absent from persisted settings.
    var terminalWidthPercent: Int {
        didSet { terminalWidthPercent = Self.clampedTerminalWidthPercent(terminalWidthPercent) }
    }

    static let terminalWidthPercentRange = 100...200
    static let terminalWidthPercentStep = 10

    /// `terminalWidthPercent` as a multiple of the screen's width.
    var terminalWidthFactor: CGFloat { CGFloat(terminalWidthPercent) / 100 }

    /// The factor the tall screen uses: `tallScreenFactor`, or 1 (the screen's own size) with "Tall terminal" off.
    var effectiveTallScreenFactor: Double {
        usesTallTerminal ? tallScreenFactor : 1
    }

    /// The settings this device pins, which win over a server's `@voicemux-*` options. Everything else follows
    /// the server, then the built-in default.
    var overriddenKeys: Set<TerminalSettingKey>

    /// Items this device adds after a toolbar's or composer row's base list, by profile name, with `"*"` for every
    /// profile. They follow a server's tmux lists too.
    var toolbarAdditions: [String: [DeviceInputItem]]
    var composerAdditions: [String: [DeviceInputItem]]

    /// Whether this device adds items for an app, not only for `default` or every app, so the app in the focused
    /// pane matters on any server.
    var addsForPaneProfiles: Bool {
        (Array(toolbarAdditions) + Array(composerAdditions)).contains { profile, items in
            profile != InputSurfaceResolver.defaultProfile && profile != InputSurfaceResolver.everyProfile
                && !items.isEmpty
        }
    }

    /// The composer row's own list when the server defines none, as `toolbarKeys` is the toolbar's. Starts empty.
    var composerBase: [DeviceInputItem]

    init(
        fontSize: Float32?,
        theme: TerminalTheme,
        allowInsecureRSAHostKeys: Bool = false,
        zoomMultipaneWindowsByDefault: Bool = false,
        predictsTyping: Bool = true,
        toolbarKeys: TerminalToolbarKeys = .default,
        vibratesForBellsAndAgents: Bool = true,
        vibratesForKeysAndButtons: Bool = true,
        font: TerminalFontChoice? = nil,
        importedFonts: [TerminalFontChoice] = [],
        agentTypesFreely: Bool = false,
        keepsScreenOn: Bool = false,
        pinchResizesText: Bool = false,
        pinchedFontSize: Float32? = nil,
        shellHistoryLimit: Int = ShellHistory.defaultLimit,
        tallScreenFactor: Double = TmuxClientSizePolicy.defaultFactor,
        usesTallTerminal: Bool = true,
        terminalWidthPercent: Int = 100,
        overriddenKeys: Set<TerminalSettingKey> = [],
        toolbarAdditions: [String: [DeviceInputItem]] = [:],
        composerAdditions: [String: [DeviceInputItem]] = [:],
        composerBase: [DeviceInputItem] = []
    ) {
        self.fontSize = Self.normalizedFontSize(fontSize)
        self.theme = theme
        self.allowInsecureRSAHostKeys = allowInsecureRSAHostKeys
        self.zoomMultipaneWindowsByDefault = zoomMultipaneWindowsByDefault
        self.predictsTyping = predictsTyping
        self.toolbarKeys = toolbarKeys
        self.vibratesForBellsAndAgents = vibratesForBellsAndAgents
        self.vibratesForKeysAndButtons = vibratesForKeysAndButtons
        self.font = font
        self.importedFonts = importedFonts
        self.agentTypesFreely = agentTypesFreely
        self.keepsScreenOn = keepsScreenOn
        self.pinchResizesText = pinchResizesText
        self.pinchedFontSize = Self.normalizedFontSize(pinchedFontSize)
        self.shellHistoryLimit = Self.clampedShellHistoryLimit(shellHistoryLimit)
        self.tallScreenFactor = Self.clampedTallScreenFactor(tallScreenFactor)
        self.usesTallTerminal = usesTallTerminal
        self.terminalWidthPercent = Self.clampedTerminalWidthPercent(terminalWidthPercent)
        self.overriddenKeys = overriddenKeys
        self.toolbarAdditions = toolbarAdditions
        self.composerAdditions = composerAdditions
        self.composerBase = composerBase
    }

    /// The defaults a setting follows when neither the device nor the server sets it.
    static func builtInDefault(zoomMultipane: Bool) -> TerminalSettings {
        var settings = Self.default
        settings.zoomMultipaneWindowsByDefault = zoomMultipane
        return settings
    }

    private enum CodingKeys: String, CodingKey {
        case fontSize
        case theme
        case allowInsecureRSAHostKeys
        case zoomMultipaneWindowsByDefault
        case predictsTyping
        case toolbarKeys
        case vibratesForBellsAndAgents
        case vibratesForKeysAndButtons
        case font
        case importedFonts
        case agentTypesFreely
        case keepsScreenOn
        case pinchResizesText
        case pinchedFontSize
        case shellHistoryLimit
        case tallScreenFactor
        case usesTallTerminal
        case terminalWidthPercent
        case overriddenKeys
        case toolbarAdditions
        case composerAdditions
        case composerBase
    }

    // Custom decoding keeps older persisted settings (written before these keys
    // existed) loadable rather than failing the whole store on a missing key.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let deviceDefaultZoom = decoder.userInfo[.terminalSettingsDefaultMultipaneZoom] as? Bool ?? false
        self.init(
            fontSize: try container.decodeIfPresent(Float32.self, forKey: .fontSize),
            theme: try container.decodeIfPresent(TerminalTheme.self, forKey: .theme) ?? Self.default.theme,
            allowInsecureRSAHostKeys: try container.decodeIfPresent(Bool.self, forKey: .allowInsecureRSAHostKeys) ?? false,
            zoomMultipaneWindowsByDefault: try container.decodeIfPresent(
                Bool.self,
                forKey: .zoomMultipaneWindowsByDefault
            ) ?? deviceDefaultZoom,
            predictsTyping: try container.decodeIfPresent(Bool.self, forKey: .predictsTyping) ?? true,
            toolbarKeys: try container.decodeIfPresent(
                TerminalToolbarKeys.self,
                forKey: .toolbarKeys
            ) ?? .default,
            vibratesForBellsAndAgents: try container.decodeIfPresent(
                Bool.self,
                forKey: .vibratesForBellsAndAgents
            ) ?? true,
            vibratesForKeysAndButtons: try container.decodeIfPresent(
                Bool.self,
                forKey: .vibratesForKeysAndButtons
            ) ?? true,
            font: try container.decodeIfPresent(TerminalFontChoice.self, forKey: .font),
            importedFonts: try container.decodeIfPresent([TerminalFontChoice].self, forKey: .importedFonts) ?? [],
            agentTypesFreely: try container.decodeIfPresent(Bool.self, forKey: .agentTypesFreely) ?? false,
            keepsScreenOn: try container.decodeIfPresent(Bool.self, forKey: .keepsScreenOn) ?? false,
            pinchResizesText: try container.decodeIfPresent(Bool.self, forKey: .pinchResizesText) ?? false,
            pinchedFontSize: try container.decodeIfPresent(Float32.self, forKey: .pinchedFontSize),
            shellHistoryLimit: try container.decodeIfPresent(Int.self, forKey: .shellHistoryLimit)
                ?? ShellHistory.defaultLimit,
            tallScreenFactor: try container.decodeIfPresent(Double.self, forKey: .tallScreenFactor)
                ?? TmuxClientSizePolicy.defaultFactor,
            usesTallTerminal: try container.decodeIfPresent(Bool.self, forKey: .usesTallTerminal) ?? true,
            terminalWidthPercent: try container.decodeIfPresent(Int.self, forKey: .terminalWidthPercent) ?? 100,
            toolbarAdditions: try container.decodeIfPresent(
                [String: [DeviceInputItem]].self,
                forKey: .toolbarAdditions
            ) ?? [:],
            composerAdditions: try container.decodeIfPresent(
                [String: [DeviceInputItem]].self,
                forKey: .composerAdditions
            ) ?? [:],
            composerBase: try container.decodeIfPresent([DeviceInputItem].self, forKey: .composerBase) ?? []
        )
        if let keys = try container.decodeIfPresent(Set<TerminalSettingKey>.self, forKey: .overriddenKeys) {
            overriddenKeys = keys
        } else {
            // Settings saved before overrides existed: whatever differs from the defaults was chosen here.
            overriddenKeys = differingKeys(from: Self.builtInDefault(zoomMultipane: deviceDefaultZoom))
        }
    }

    /// The keys whose value here is not the one in `other`.
    func differingKeys(from other: TerminalSettings) -> Set<TerminalSettingKey> {
        var keys: Set<TerminalSettingKey> = []
        if theme != other.theme { keys.insert(.theme) }
        if font != other.font { keys.insert(.font) }
        if fontSize != other.fontSize { keys.insert(.fontSize) }
        if predictsTyping != other.predictsTyping { keys.insert(.predictsTyping) }
        if zoomMultipaneWindowsByDefault != other.zoomMultipaneWindowsByDefault { keys.insert(.zoomMultipane) }
        if vibratesForBellsAndAgents != other.vibratesForBellsAndAgents { keys.insert(.hapticsBells) }
        if vibratesForKeysAndButtons != other.vibratesForKeysAndButtons { keys.insert(.hapticsKeys) }
        return keys
    }

    /// Takes `key`'s value from `other`, leaving every other setting as it is.
    mutating func setValue(of key: TerminalSettingKey, from other: TerminalSettings) {
        switch key {
        case .theme: theme = other.theme
        case .font: font = other.font
        case .fontSize: fontSize = other.fontSize
        case .predictsTyping: predictsTyping = other.predictsTyping
        case .zoomMultipane: zoomMultipaneWindowsByDefault = other.zoomMultipaneWindowsByDefault
        case .hapticsBells: vibratesForBellsAndAgents = other.vibratesForBellsAndAgents
        case .hapticsKeys: vibratesForKeysAndButtons = other.vibratesForKeysAndButtons
        }
    }

    /// Whether the terminal draws these settings as it draws `other`: the same theme, face and size it draws at
    /// (`terminalFontSize`, so a pinch's size counts and Settings' alone doesn't while a pinch's is in effect).
    func hasSameTerminalAppearance(as other: TerminalSettings) -> Bool {
        terminalFontSize == other.terminalFontSize && theme == other.theme && font == other.font
    }

    var ghosttyConfigContents: String? {
        ghosttyConfigContents(effectiveFontSize: nil)
    }

    func ghosttyConfigContents(effectiveFontSize: Float32?) -> String? {
        var lines = theme.ghosttyConfigLines
        if let effectiveFontSize = effectiveFontSize ?? fontSize {
            lines.append("font-size = \(Self.configString(for: effectiveFontSize))")
        }
        // A font whose file is gone falls back to Ghostty's default rather than a missing family.
        if let font, font.isAvailable {
            lines.append("font-family = \(font.familyName)")
        }

        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func clampedShellHistoryLimit(_ value: Int) -> Int {
        min(max(value, shellHistoryLimits.lowerBound), shellHistoryLimits.upperBound)
    }

    /// Within the range first, then the nearest step (a half rounds up).
    private static func clampedTerminalWidthPercent(_ value: Int) -> Int {
        let clamped = min(max(value, terminalWidthPercentRange.lowerBound), terminalWidthPercentRange.upperBound)
        let step = terminalWidthPercentStep
        return (clamped + step / 2) / step * step
    }

    private static func clampedTallScreenFactor(_ value: Double) -> Double {
        let range = TmuxClientSizePolicy.factorRange
        guard value.isFinite else { return TmuxClientSizePolicy.defaultFactor }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// The font size a pinch to resize text (`pinchResizesText`) shows: the size the pinch started at, changed by
    /// half the pinch's change in scale (`pinchTextSensitivity`), in the Font size stepper's whole-point steps and
    /// within its limits, as Settings would save it.
    static func pinchedFontSize(from start: Float32, scale: CGFloat) -> Float32 {
        guard start.isFinite, scale.isFinite, scale > 0 else { return start }
        let scaled = (CGFloat(start) * (1 + (scale - 1) * pinchTextSensitivity)).rounded()
        return min(max(Float32(scaled), minimumFontSize), maximumFontSize)
    }

    /// How much of a pinch's change in scale the text takes: a size step needs twice the change a full one would,
    /// so a pinch passes through half as many sizes, each of which draws.
    static let pinchTextSensitivity: CGFloat = 0.5

    private static func normalizedFontSize(_ value: Float32?) -> Float32? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, minimumFontSize), maximumFontSize)
    }

    private static func configString(for value: Float32) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }

        return String(format: "%.2f", value)
    }
}

extension CodingUserInfoKey {
    static let terminalSettingsDefaultMultipaneZoom = CodingUserInfoKey(
        rawValue: "terminalSettingsDefaultMultipaneZoom"
    )!
}
