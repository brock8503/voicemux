import SwiftUI

/// Where the setup wizard's look and key pages read and write settings. Every edit applies at once, as Settings'
/// do. `VoiceMuxRootModel` is the app's; the tests use a fake.
@MainActor
protocol SetupSettingsWriting: AnyObject {
    /// What the pages show and preview: the settings of the server on screen, or the library's.
    var setupShownSettings: TerminalSettings { get }
    /// Whether the shown server's tmux config sets its own toolbar, which this iPhone's keys then don't apply to.
    var setupTmuxSetsToolbar: Bool { get }
    /// The settings the shown server's tmux config sets.
    var setupTmuxSets: Set<TerminalSettingKey> { get }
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

/// What the look and key pages say, apart from the views.
enum SetupLookRules {
    /// "Dracula, 13 pt", or "Dracula, default size".
    static func lookSummary(_ settings: TerminalSettings) -> String {
        let size = settings.fontSize.map { "\(Int($0)) pt" } ?? "default size"
        return "\(settings.theme.displayName), \(size)"
    }

    /// Said on the key pages when the server's tmux config sets its own toolbar.
    static func toolbarNote(tmuxSetsToolbar: Bool) -> String? {
        tmuxSetsToolbar ? "This server's tmux config sets its own toolbar; these keys are for other servers." : nil
    }
}

/// What each control's change writes, apart from the views so the tests can drive them.
@MainActor
enum SetupLookEdits {
    static func setTheme(_ theme: TerminalTheme, writer: some SetupSettingsWriting) {
        writer.setupSetPinned(.theme) { $0.theme = theme }
    }

    /// Nil is the built-in size ("Use default size").
    static func setFontSize(_ size: Float32?, writer: some SetupSettingsWriting) {
        let clamped = size.map { min(max($0, TerminalSettings.minimumFontSize), TerminalSettings.maximumFontSize) }
        writer.setupSetPinned(.fontSize) { $0.fontSize = clamped }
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

    /// The toolbar keys and composer row sections edit a whole `TerminalSettings`; only their lists are saved.
    static func setInputLists(_ edited: TerminalSettings, writer: some SetupSettingsWriting) {
        let shown = writer.setupShownSettings
        if edited.toolbarKeys != shown.toolbarKeys {
            writer.setupSetDeviceOnly("toolbarKeys") { $0.toolbarKeys = edited.toolbarKeys }
        }
        if edited.composerBase != shown.composerBase {
            writer.setupSetDeviceOnly("composerRow") { $0.composerBase = edited.composerBase }
        }
    }
}

/// Bindings from the writer onto Settings' shared controls (App/TerminalSettingsControls.swift).
@MainActor
struct SetupLookBindings<Writer: SetupSettingsWriting> {
    let writer: Writer

    private var shown: TerminalSettings { writer.setupShownSettings }

    var theme: Binding<TerminalTheme> {
        Binding(get: { shown.theme }, set: { SetupLookEdits.setTheme($0, writer: writer) })
    }

    var useDefaultFontSize: Binding<Bool> {
        Binding(
            get: { shown.fontSize == nil },
            set: { SetupLookEdits.setFontSize($0 ? nil : TerminalSettings.defaultExplicitFontSize, writer: writer) }
        )
    }

    var explicitFontSize: Binding<Double> {
        Binding(
            get: { Double(shown.fontSize ?? TerminalSettings.defaultExplicitFontSize) },
            set: { SetupLookEdits.setFontSize(Float32($0), writer: writer) }
        )
    }

    var pinchResizesText: Binding<Bool> {
        Binding(get: { shown.pinchResizesText }, set: { SetupLookEdits.setPinchResizesText($0, writer: writer) })
    }

    var terminalWidthPercent: Binding<Int> {
        Binding(get: { shown.terminalWidthPercent }, set: { SetupLookEdits.setTerminalWidthPercent($0, writer: writer) })
    }

    var usesTallTerminal: Binding<Bool> {
        Binding(get: { shown.usesTallTerminal }, set: { SetupLookEdits.setUsesTallTerminal($0, writer: writer) })
    }

    var keepsScreenOn: Binding<Bool> {
        Binding(get: { shown.keepsScreenOn }, set: { SetupLookEdits.setKeepsScreenOn($0, writer: writer) })
    }

    var shellHistoryLimit: Binding<Int> {
        Binding(get: { shown.shellHistoryLimit }, set: { SetupLookEdits.setHistoryLimit($0, writer: writer) })
    }

    var inputLists: Binding<TerminalSettings> {
        Binding(get: { shown }, set: { SetupLookEdits.setInputLists($0, writer: writer) })
    }
}

/// Where `key`'s value comes from, with Use tmux value, as Settings shows it under the control; nothing when the
/// shown server has no tmux config.
struct SetupSettingSourceLine: View {
    @ObservedObject var model: VoiceMuxRootModel
    let key: TerminalSettingKey
    let title: String

    var body: some View {
        if let serverID = model.settingsServerID, model.tmuxConfigs[serverID] != nil {
            TerminalSettingSourceLine(
                key: key,
                title: title,
                source: model.terminalSettingSource(of: key, serverID: serverID),
                tmuxValue: model.tmuxValueDescription(of: key, serverID: serverID),
                tmuxValueIsMissing: model.tmuxValueIsMissing(of: key, serverID: serverID),
                onUseTmuxValue: { model.setupFollowTmux(key) }
            )
        }
    }
}

/// A look or keys page: a Form, as Settings is, opening with the page's heading and its live preview, then
/// `content`'s sections drawn from the settings on screen, redrawn as they change. The previews list this
/// iPhone's shortcuts.
struct SetupLookForm<Content: View>: View {
    @ObservedObject var model: VoiceMuxRootModel
    @ObservedObject var shortcutStore: ShortcutStore
    let systemImage: String
    let title: String
    var subtitle: String?
    let preview: SetupPreviewParts?
    var menu: SetupPreviewMenu = .sample
    @ViewBuilder let content: (TerminalSettings) -> Content

    init(
        context: SetupContext,
        systemImage: String,
        title: String,
        subtitle: String? = nil,
        preview: SetupPreviewParts?,
        menu: SetupPreviewMenu = .sample,
        @ViewBuilder content: @escaping (TerminalSettings) -> Content
    ) {
        model = context.model
        shortcutStore = context.shortcutStore
        self.systemImage = systemImage
        self.title = title
        self.subtitle = subtitle
        self.preview = preview
        self.menu = menu
        self.content = content
    }

    var body: some View {
        let settings = model.setupShownSettings
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    // In line with the section headers under it: at the row's edge, a list row clips a title's
                    // first letter where it overhangs, as Screen's "S" does.
                    SetupPageHeading(systemImage: systemImage, title: title, subtitle: subtitle)
                        .padding(.horizontal, 16)
                    if let preview {
                        SetupLivePreview(settings: settings, parts: preview, menu: menu)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            content(settings)
        }
        .libraryHomeGroupedScrollBackground()
        .environment(\.setupPreviewShortcuts, shortcutStore.snapshot.shortcuts)
    }
}
