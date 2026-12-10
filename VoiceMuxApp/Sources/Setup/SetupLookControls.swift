import SwiftUI

/// Where the setup wizard's look and key controls read and write settings. Every edit applies at once, as Settings'
/// do. `VoiceMuxRootModel` is the app's; the tests use a fake.
@MainActor
protocol SetupSettingsWriting: AnyObject {
    /// What the pages show and preview: the settings of the server on screen, or the library's.
    var setupShownSettings: TerminalSettings { get }
    /// Whether the shown server's tmux config sets its own toolbar, which this iPhone's keys then don't apply to.
    var setupTmuxSetsToolbar: Bool { get }
    /// The settings the shown server's tmux config sets.
    var setupTmuxSets: Set<TerminalSettingKey> { get }
    /// The settings this iPhone pins over every server's tmux config.
    var setupPinnedKeys: Set<TerminalSettingKey> { get }
    /// Sets a setting tmux can set and pins it on this iPhone, so the pick wins over the server's.
    func setupSetPinned(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void)
    /// Sets a setting only this iPhone has; `change` names it in the log.
    func setupSetDeviceOnly(_ change: String, _ mutation: @escaping (inout TerminalSettings) -> Void)
    /// Lets `key` follow the server's tmux config again.
    func setupFollowTmux(_ key: TerminalSettingKey)
}

extension VoiceMuxRootModel: SetupSettingsWriting {
    var setupShownSettings: TerminalSettings {
        effectiveTerminalSettings(serverID: settingsServerID)
    }

    var setupTmuxSetsToolbar: Bool {
        settingsServerID.flatMap { tmuxConfigs[$0] }?.definesAny(.toolbar) == true
    }

    var setupTmuxSets: Set<TerminalSettingKey> {
        Set(TerminalSettingKey.allCases.filter { tmuxValueDescription(of: $0, serverID: settingsServerID) != nil })
    }

    var setupPinnedKeys: Set<TerminalSettingKey> {
        terminalSettings.overriddenKeys
    }

    /// As Settings does: where the server's tmux sets `key`, the pick is pinned even when it is the server's own
    /// value, so it stays when the server's changes.
    func setupSetPinned(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        let serverID = settingsServerID
        let pins = setupTmuxSets.contains(key)
        VoiceMuxLog.info(.settings, "setup.look.changed", ["setting": key.rawValue])
        Task {
            if pins {
                await pinTerminalSetting(key, serverID: serverID, mutation)
            } else {
                await setTerminalSettingOverride(serverID: serverID, mutation)
            }
        }
    }

    func setupSetDeviceOnly(_ change: String, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        VoiceMuxLog.info(.settings, "setup.look.changed", ["setting": change])
        Task { await updateTerminalSettings(mutation) }
    }

    func setupFollowTmux(_ key: TerminalSettingKey) {
        VoiceMuxLog.info(.settings, "setup.look.changed", ["setting": key.rawValue])
        Task { await clearTerminalSettingOverride(key) }
    }
}

/// What the controls' chips show and what tapping one does, apart from the views.
enum SetupLookRules {
    /// The key chips: the toolbar's keys (on), then the default keys not on it (off), in default order.
    static func keyChips(_ keys: TerminalToolbarKeys) -> [(key: TerminalToolbarKey, isOn: Bool)] {
        let missing = TerminalToolbarKeys.default.values.filter { !keys.values.contains($0) }
        return keys.values.map { ($0, true) } + missing.map { ($0, false) }
    }

    /// The toolbar always keeps one key.
    static func canRemove(_ key: TerminalToolbarKey, from keys: TerminalToolbarKeys) -> Bool {
        keys.values.contains(key) && keys.count > 1
    }

    /// Takes an on key off the toolbar unless it is the last; puts an off key at the end.
    static func toggling(_ key: TerminalToolbarKey, in keys: TerminalToolbarKeys) -> TerminalToolbarKeys {
        guard keys.values.contains(key) else {
            var added = keys
            added.append(key)
            return added
        }
        guard canRemove(key, from: keys) else { return keys }
        return TerminalToolbarKeys(keys.values.filter { $0 != key })
    }

    /// The keys the composer row's chips offer.
    static let composerChipKeys: [TerminalToolbarKey] = [.history, .tab, .escape, .control, .arrowUp, .arrowDown]

    /// The row as it shows: an empty one holds history.
    private static func shownComposer(_ base: [DeviceInputItem]) -> [DeviceInputItem] {
        base.isEmpty ? [.key(.history)] : base
    }

    static func composerChipIsOn(_ key: TerminalToolbarKey, in base: [DeviceInputItem]) -> Bool {
        shownComposer(base).contains(.key(key))
    }

    /// History alone can't go: the empty row would show it anyway.
    static func canRemoveComposer(_ key: TerminalToolbarKey, from base: [DeviceInputItem]) -> Bool {
        shownComposer(base) != [.key(.history)] || key != .history
    }

    /// Adds `key` to the end of the row as it shows, or takes it out; shortcuts stay where they are. A row left
    /// empty is saved empty, so it holds history again.
    static func togglingComposer(_ key: TerminalToolbarKey, in base: [DeviceInputItem]) -> [DeviceInputItem] {
        let shown = shownComposer(base)
        guard shown.contains(.key(key)) else { return shown + [.key(key)] }
        guard canRemoveComposer(key, from: base) else { return base }
        return shown.filter { $0 != .key(key) }
    }

    /// "FONT SIZE · 13 PT", or "FONT SIZE · DEFAULT" for the built-in size.
    static func fontSizeLabel(_ size: Float32?) -> String {
        guard let size else { return "FONT SIZE · DEFAULT" }
        return "FONT SIZE · \(Int(size)) PT"
    }

    /// "Dracula, 13 pt", or "Dracula, default size".
    static func lookSummary(_ settings: TerminalSettings) -> String {
        let size = settings.fontSize.map { "\(Int($0)) pt" } ?? "default size"
        return "\(settings.theme.displayName), \(size)"
    }

    /// Said on the key pages when the server's tmux config sets its own toolbar.
    static func toolbarNote(tmuxSetsToolbar: Bool) -> String? {
        tmuxSetsToolbar ? "This server's tmux config sets its own toolbar; these keys are for other servers." : nil
    }

    /// The line saying a pick wins over what the server's tmux sets, for theme and font size; nil when tmux sets
    /// neither.
    static func overrideNote(for key: TerminalSettingKey, tmuxSets: Set<TerminalSettingKey>) -> String? {
        guard tmuxSets.contains(key) else { return nil }
        let what: String
        switch key {
        case .theme: what = "theme"
        case .fontSize: what = "font size"
        default: return nil
        }
        return "Your pick overrides this server's tmux \(what) on this iPhone. Tap Default or use Settings to follow tmux again."
    }
}

/// What each control's taps write, apart from the views so the tests can drive them.
@MainActor
enum SetupLookEdits {
    static func themeShowsDefault(writer: some SetupSettingsWriting) -> Bool {
        writer.setupTmuxSets.contains(.theme)
    }

    /// Whether the theme is the server's tmux one rather than this iPhone's pick.
    static func themeFollowsTmux(writer: some SetupSettingsWriting) -> Bool {
        themeShowsDefault(writer: writer) && !writer.setupPinnedKeys.contains(.theme)
    }

    /// Picks `theme`, or with nil follows the server's tmux theme again.
    static func chooseTheme(_ theme: TerminalTheme?, writer: some SetupSettingsWriting) {
        guard let theme else {
            writer.setupFollowTmux(.theme)
            return
        }
        writer.setupSetPinned(.theme) { $0.theme = theme }
    }

    /// Default is tmux's size where the server's tmux sets one, else the built-in size.
    static func fontSizeIsDefault(writer: some SetupSettingsWriting) -> Bool {
        if writer.setupTmuxSets.contains(.fontSize) { return !writer.setupPinnedKeys.contains(.fontSize) }
        return writer.setupShownSettings.fontSize == nil
    }

    /// Moving the slider pins the size, even onto tmux's own value.
    static func setFontSize(_ size: Float32, writer: some SetupSettingsWriting) {
        let clamped = min(max(size, TerminalSettings.minimumFontSize), TerminalSettings.maximumFontSize)
        let followsTmux = writer.setupTmuxSets.contains(.fontSize) && !writer.setupPinnedKeys.contains(.fontSize)
        guard clamped != writer.setupShownSettings.fontSize || followsTmux else { return }
        writer.setupSetPinned(.fontSize) { $0.fontSize = clamped }
    }

    static func chooseDefaultFontSize(writer: some SetupSettingsWriting) {
        if writer.setupTmuxSets.contains(.fontSize) {
            writer.setupFollowTmux(.fontSize)
        } else {
            writer.setupSetPinned(.fontSize) { $0.fontSize = nil }
        }
    }

    static func toggleKey(_ key: TerminalToolbarKey, writer: some SetupSettingsWriting) {
        let keys = writer.setupShownSettings.toolbarKeys
        let toggled = SetupLookRules.toggling(key, in: keys)
        guard toggled != keys else { return }
        writer.setupSetDeviceOnly("toolbarKeys") { $0.toolbarKeys = toggled }
    }

    /// Add's list can add a key already on the toolbar, as Settings' can.
    static func appendKey(_ key: TerminalToolbarKey, writer: some SetupSettingsWriting) {
        writer.setupSetDeviceOnly("toolbarKeys") { $0.toolbarKeys.append(key) }
    }

    static func toggleComposer(_ key: TerminalToolbarKey, writer: some SetupSettingsWriting) {
        let base = writer.setupShownSettings.composerBase
        let toggled = SetupLookRules.togglingComposer(key, in: base)
        guard toggled != base else { return }
        writer.setupSetDeviceOnly("composerRow") { $0.composerBase = toggled }
    }

    /// Off, the pinched size goes too, as Settings does.
    static func setPinchResizesText(_ isOn: Bool, writer: some SetupSettingsWriting) {
        writer.setupSetDeviceOnly("pinch") { settings in
            settings.pinchResizesText = isOn
            if !isOn { settings.pinchedFontSize = nil }
        }
    }

    static func setKeepsScreenOn(_ isOn: Bool, writer: some SetupSettingsWriting) {
        writer.setupSetDeviceOnly("screen") { $0.keepsScreenOn = isOn }
    }

    static func setUsesTallTerminal(_ isOn: Bool, writer: some SetupSettingsWriting) {
        writer.setupSetDeviceOnly("screen") { $0.usesTallTerminal = isOn }
    }

    static func setTerminalWidthPercent(_ percent: Int, writer: some SetupSettingsWriting) {
        guard percent != writer.setupShownSettings.terminalWidthPercent else { return }
        writer.setupSetDeviceOnly("screen") { $0.terminalWidthPercent = percent }
    }

    static func setHistoryLimit(_ limit: Int, writer: some SetupSettingsWriting) {
        guard limit != writer.setupShownSettings.shellHistoryLimit else { return }
        writer.setupSetDeviceOnly("historyLimit") { $0.shellHistoryLimit = limit }
    }
}

/// Lays chips out in rows, wrapping onto the next when one doesn't fit, 8 points apart both ways.
struct SetupChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .init(width: size.width, height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// One chip: filled in the accent when on, plain otherwise.
struct SetupChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(VoiceMuxFont.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(isOn ? AnyShapeStyle(VoiceMuxAccent.onFill) : AnyShapeStyle(.primary))
                .background(
                    Capsule().fill(isOn ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(VoiceMuxAppPalette.separator))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The line under a control saying the pick wins over the server's tmux config.
private struct SetupOverrideNote: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("setup.override-note")
        }
    }
}

/// The terminal themes as chips, with Default when the server's tmux sets one.
struct SetupThemeChips<Writer: SetupSettingsWriting & ObservableObject>: View {
    @ObservedObject var writer: Writer

    init(writer: Writer) {
        self.writer = writer
    }

    var body: some View {
        let follows = SetupLookEdits.themeFollowsTmux(writer: writer)
        let theme = writer.setupShownSettings.theme
        VStack(alignment: .leading, spacing: 8) {
            SetupChipFlow {
                if SetupLookEdits.themeShowsDefault(writer: writer) {
                    SetupChip(title: "Default", isOn: follows) { SetupLookEdits.chooseTheme(nil, writer: writer) }
                        .accessibilityIdentifier("setup.theme.default")
                        .accessibilityValue(follows ? "selected" : "")
                }
                ForEach(TerminalTheme.allCases) { option in
                    let isOn = !follows && option == theme
                    SetupChip(title: option.pickerTitle, isOn: isOn) { SetupLookEdits.chooseTheme(option, writer: writer) }
                        .accessibilityIdentifier("setup.theme.\(option.rawValue)")
                        .accessibilityValue(isOn ? "selected" : "")
                }
            }
            SetupOverrideNote(text: SetupLookRules.overrideNote(for: .theme, tmuxSets: writer.setupTmuxSets))
        }
    }
}

/// The font size: a slider over the sizes the terminal draws, and Default.
struct SetupFontSizeControl<Writer: SetupSettingsWriting & ObservableObject>: View {
    @ObservedObject var writer: Writer

    init(writer: Writer) {
        self.writer = writer
    }

    var body: some View {
        let size = writer.setupShownSettings.fontSize
        let isDefault = SetupLookEdits.fontSizeIsDefault(writer: writer)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { Double(size ?? TerminalSettings.defaultExplicitFontSize) },
                        set: { SetupLookEdits.setFontSize(Float32($0.rounded()), writer: writer) }
                    ),
                    in: Double(TerminalSettings.minimumFontSize)...Double(TerminalSettings.maximumFontSize),
                    step: 1
                )
                .accessibilityIdentifier("setup.font-size")
                .accessibilityValue(size.map { "\(Int($0)) pt" } ?? "default")
                SetupChip(title: "Default", isOn: isDefault) { SetupLookEdits.chooseDefaultFontSize(writer: writer) }
                    .accessibilityIdentifier("setup.font-size.default")
                    .accessibilityValue(isDefault ? "selected" : "")
            }
            SetupOverrideNote(text: SetupLookRules.overrideNote(for: .fontSize, tmuxSets: writer.setupTmuxSets))
        }
    }
}

/// The toolbar's keys as chips: tapping an on key takes it off, an off one adds it, and add lists every key.
struct SetupToolbarKeyChips<Writer: SetupSettingsWriting & ObservableObject>: View {
    @ObservedObject var writer: Writer
    @State private var isAdding = false

    init(writer: Writer) {
        self.writer = writer
    }

    var body: some View {
        let keys = writer.setupShownSettings.toolbarKeys
        SetupChipFlow {
            ForEach(SetupLookRules.keyChips(keys), id: \.key) { chip in
                SetupChip(title: chip.key.toolbarTitle, isOn: chip.isOn) { SetupLookEdits.toggleKey(chip.key, writer: writer) }
                    .disabled(chip.isOn && !SetupLookRules.canRemove(chip.key, from: keys))
                    .accessibilityIdentifier("setup.keys.\(chip.key.rawValue)")
                    .accessibilityLabel(chip.key.settingsTitle)
                    .accessibilityValue(chip.isOn ? "on" : "off")
            }
            SetupChip(title: "+ add", isOn: false) { isAdding = true }
                .accessibilityIdentifier("setup.keys.add")
        }
        .sheet(isPresented: $isAdding) {
            NavigationStack {
                TerminalToolbarKeyAddView { key in
                    SetupLookEdits.appendKey(key, writer: writer)
                }
            }
        }
    }
}

/// The keys the composer row can hold, as chips.
struct SetupComposerRowChips<Writer: SetupSettingsWriting & ObservableObject>: View {
    @ObservedObject var writer: Writer

    init(writer: Writer) {
        self.writer = writer
    }

    var body: some View {
        let base = writer.setupShownSettings.composerBase
        SetupChipFlow {
            ForEach(SetupLookRules.composerChipKeys, id: \.self) { key in
                let isOn = SetupLookRules.composerChipIsOn(key, in: base)
                SetupChip(title: key.toolbarTitle, isOn: isOn) { SetupLookEdits.toggleComposer(key, writer: writer) }
                    .disabled(isOn && !SetupLookRules.canRemoveComposer(key, from: base))
                    .accessibilityIdentifier("setup.composer.\(key.rawValue)")
                    .accessibilityLabel(key.settingsTitle)
                    .accessibilityValue(isOn ? "on" : "off")
            }
        }
    }
}

/// How many commands the history key lists.
struct SetupHistoryLimitControl<Writer: SetupSettingsWriting & ObservableObject>: View {
    @ObservedObject var writer: Writer

    init(writer: Writer) {
        self.writer = writer
    }

    var body: some View {
        let limit = writer.setupShownSettings.shellHistoryLimit
        Stepper(
            value: Binding(get: { limit }, set: { SetupLookEdits.setHistoryLimit($0, writer: writer) }),
            in: TerminalSettings.shellHistoryLimits,
            step: TerminalSettings.shellHistoryLimitStep
        ) {
            Text("Last \(limit) commands")
                .font(VoiceMuxFont.body)
                .monospacedDigit()
        }
        .accessibilityIdentifier("setup.history-limit")
        .accessibilityValue("\(limit)")
    }
}

/// A rounded card of small print, like the mock's "Also:" note.
struct SetupSettingsNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(VoiceMuxAppPalette.separator))
    }
}

/// A small-caps label over a control: "THEME", "FONT SIZE · 13 PT".
struct SetupSectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.font(.footnote, weight: .semibold))
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A look or keys page: its title, an optional subtitle, then `content` drawn from the settings on screen, redrawn as
/// they change. The previews in it list this iPhone's shortcuts.
struct SetupLookPage<Content: View>: View {
    @ObservedObject var model: VoiceMuxRootModel
    @ObservedObject var shortcutStore: ShortcutStore
    let title: String
    var subtitle: String?
    @ViewBuilder let content: (TerminalSettings) -> Content

    init(
        context: SetupContext,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: @escaping (TerminalSettings) -> Content
    ) {
        model = context.model
        shortcutStore = context.shortcutStore
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(VoiceMuxFont.font(.title2, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(VoiceMuxFont.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content(model.setupShownSettings)
        }
        .environment(\.setupPreviewShortcuts, shortcutStore.snapshot.shortcuts)
    }
}

/// A footnote under a control, such as the tmux toolbar note.
struct SetupFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .fixedSize(horizontal: false, vertical: true)
    }
}
