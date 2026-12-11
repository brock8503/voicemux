import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension TerminalSettings {
    /// Settings' terminal width value: the percent, and the columns tmux gets at it when a session's screen has
    /// been measured ("150% \u{00B7} 96 columns"), else the percent alone.
    static func terminalWidthLabel(percent: Int, screenColumns: Int?) -> String {
        guard let screenColumns else { return "\(percent)%" }
        let columns = TmuxClientSizePolicy.widenedColumns(UInt32(clamping: screenColumns), percent: percent)
        return "\(percent)% \u{00B7} \(columns) columns"
    }
}

/// The settings as a server's sessions see them: each setting its tmux config can set says where its value comes
/// from, and an edit becomes this iPhone's override. The server is the session on screen's, else the one last on
/// screen, and the header can pick another whose config sets something; with none, this iPhone's settings.
struct TerminalSettingsView: View {
    private var model: VoiceMuxRootModel
    private let shortcutStore: ShortcutStore
    /// The server picked in the header for this visit; nil until one is, when the model's choice applies.
    @State private var pickedServerID: UUID?
    /// The settings shown, which follow the model's but change at once as they are edited, before the save.
    @State private var settings: TerminalSettings
    @State private var isImportingFont = false
    @State private var fontImportFailed = false
    /// Settings' Detailed Logging, which records debug lines for 24 hours (`VoiceMuxLogSettings`).
    @State private var detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
    /// Settings' "Solid Backdrop Under Keyboard" experiment (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) private var isKeyboardBackdropSolid = false
    @Environment(\.logExportSessions) private var logExportSessions
    /// The exported log file the share sheet offers, nil when it's closed.
    @State private var exportedLogs: ExportedLogs?
    @State private var logExportFailed = false
    @State private var lastExportSummary = ""
    /// A wizard started from here: Settings presents its own, so it shows over Settings' sheet too.
    @State private var setupRun: SetupRun?
    /// Each group's focused-setup step, made as Settings first shows.
    @State private var setupSteps: [SetupFocus: any SetupStep] = [:]

    private struct ExportedLogs: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private static let fontContentTypes: [UTType] = ["otf", "ttf"].compactMap { UTType(filenameExtension: $0) }

    /// Opens scrolled to the agent's section, for the drawer's set-up hint.
    private let opensAtAgent: Bool

    init(
        model: VoiceMuxRootModel,
        shortcutStore: ShortcutStore,
        opensAtAgent: Bool = false
    ) {
        self.model = model
        self.shortcutStore = shortcutStore
        self.opensAtAgent = opensAtAgent
        _settings = State(initialValue: model.effectiveTerminalSettings(serverID: model.defaultTmuxInspectedServerID))
    }

    /// The servers the header can pick from: each whose tmux config applies and sets something for VoiceMux.
    private var tmuxServers: [SavedServer] {
        model.tmuxInspectableServers
    }

    /// The server whose tmux config the screen shows: the one picked, else the model's choice. A server with no
    /// `@voicemux-*` options leaves Settings as it is on every other server.
    private var tmuxServer: SavedServer? {
        let servers = tmuxServers
        if let picked = servers.first(where: { $0.id == pickedServerID }) { return picked }
        return model.defaultTmuxInspectedServerID.flatMap { id in servers.first { $0.id == id } }
    }

    /// The server whose shell history Settings speaks for: the inspected one, else the one on screen.
    private var shellHistoryServerID: UUID? {
        tmuxServer?.id ?? model.settingsServerID
    }

    /// The settings of the inspected server's sessions, or this iPhone's with none.
    private var inspectedTerminalSettings: TerminalSettings {
        model.effectiveTerminalSettings(serverID: tmuxServer?.id)
    }

    /// The header: a menu of the servers when there is more than one, else the server's name.
    @ViewBuilder
    private func tmuxServerHeader(_ server: SavedServer) -> some View {
        if tmuxServers.count > 1 {
            VoiceMuxMenuPicker(
                title: "Config from",
                selection: Binding(get: { server.id }, set: { pickedServerID = $0 }),
                valueTitle: Self.tmuxServerTitle(server)
            ) {
                ForEach(tmuxServers) { option in
                    Text(Self.tmuxServerTitle(option)).tag(option.id)
                }
            }
            .tint(.secondary)
            .accessibilityIdentifier("settings.tmux.server")
        } else {
            Text("Config from: \(Self.tmuxServerTitle(server))")
                .accessibilityIdentifier("settings.tmux.header")
        }
    }

    private static func tmuxServerTitle(_ server: SavedServer) -> String {
        "\(server.displayName) (tmux)"
    }

    /// Where `key`'s value comes from, with `Use tmux value` when this iPhone overrides the server's; it goes
    /// under the setting's control, in the control's row.
    @ViewBuilder
    private func sourceLine(_ key: TerminalSettingKey, title: String) -> some View {
        if let server = tmuxServer {
            TerminalSettingSourceLine(
                key: key,
                title: title,
                source: model.terminalSettingSource(of: key, serverID: server.id),
                tmuxValue: model.tmuxValueDescription(of: key, serverID: server.id),
                tmuxValueIsMissing: model.tmuxValueIsMissing(of: key, serverID: server.id),
                onUseTmuxValue: {
                    Task { await model.clearTerminalSettingOverride(key) }
                }
            )
        }
    }

    /// Who the settings come from, and what the server's tmux config got wrong.
    @ViewBuilder
    private var tmuxConfigSection: some View {
        if let server = tmuxServer {
            let config = model.tmuxConfigs[server.id]
            let problems = model.tmuxConfigProblems(serverID: server.id)
            Section {
                tmuxServerHeader(server)
                if config?.isNewerSchema == true {
                    Text(TmuxConfigProblemsView.newerSchemaMessage)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.tmux.newer-schema")
                }
                NavigationLink {
                    TmuxConfigProblemsView(problems: problems, isNewerSchema: config?.isNewerSchema == true)
                } label: {
                    LabeledContent("tmux config") {
                        Text(problems.isEmpty ? "No problems" : "\(problems.count)")
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
                .accessibilityValue(
                    problems.isEmpty ? "No problems" : "\(problems.count) problem\(problems.count == 1 ? "" : "s")"
                )
                .accessibilityIdentifier("settings.tmuxProblems")
            } footer: {
                Text("Settings you change here stay on this iPhone and win over the server's.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
    }

    private var themePicker: some View {
        TerminalThemePicker(selection: themeBinding)
    }

    var body: some View {
        ScrollViewReader { proxy in
            form.task {
                guard opensAtAgent else { return }
                // Once the sheet is up: a scroll while it still slides in is dropped.
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation { proxy.scrollTo(AgentSettingsSection.scrollAnchor, anchor: UnitPoint(x: 0.5, y: 0.15)) }
            }
        }
    }

    private var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    /// A group's row, once its step is made: made once per Settings, not on every redraw.
    @ViewBuilder
    private func setupGroupRow(_ focus: SetupFocus) -> some View {
        if let step = setupSteps[focus] {
            SetupGroupRow(focus: focus, step: step) {
                setupRun = SetupStepCatalog.focusedRun(focus, step: step, context: setupContext)
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                SetupRunAgainRow { setupRun = SetupStepCatalog.againRun(context: setupContext) }
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "Server") {
                setupGroupRow(.server)
            }
            .homeListRowSurface()

            tmuxConfigSection

            Section {
                setupGroupRow(.terminal)

                VoiceMuxMenuPicker(
                    title: "Typeface",
                    selection: typefaceBinding,
                    valueTitle: typefaceBinding.wrappedValue?.familyName ?? Self.defaultTypefaceTitle
                ) {
                    Text(Self.defaultTypefaceTitle).tag(TerminalFontChoice?.none)
                    ForEach(settings.importedFonts, id: \.self) { font in
                        Text(font.familyName).tag(Optional(font))
                    }
                }
                .tint(.secondary)
                .accessibilityIdentifier("settings.typeface")
                .settingSourceLine(sourceLine(.font, title: "Typeface"))

                if let font = settings.font, settings.importedFonts.contains(font) {
                    Button("Remove \(font.familyName)", role: .destructive) {
                        removeImportedFont(font)
                    }
                    .accessibilityIdentifier("settings.typeface.remove")
                }

                Button("Import Font\u{2026}") {
                    isImportingFont = true
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.typeface.import")

                TerminalFontSizeRows(
                    fontSize: settings.fontSize,
                    useDefault: useDefaultFontBinding,
                    explicitSize: explicitFontSizeBinding,
                    sourceLine: sourceLine(.fontSize, title: "Font size")
                )

                TerminalPinchToggle(isOn: pinchResizesTextBinding)
            } header: {
                VoiceMuxSectionHeader("Font")
            } footer: {
                if fontImportFailed {
                    Text("That file isn't a font VoiceMux can use.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(.red)
                }
            }
            .homeListRowSurface()
            .fileImporter(
                isPresented: $isImportingFont,
                allowedContentTypes: Self.fontContentTypes,
                onCompletion: handleFontImport
            )

            TerminalWidthSection(percent: terminalWidthPercentBinding, screenColumns: model.focusedScreenColumns)

            Section(voiceMuxHeader: "Theme") {
                themePicker
                    .settingSourceLine(sourceLine(.theme, title: "Theme"))

                TerminalMiniPreview(settings: settings)
                    .accessibilityIdentifier("settings.theme.preview")
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
            }
            .homeListRowSurface()

            Section {
                Toggle(
                    "Zoom multipane windows",
                    isOn: zoomMultipaneWindowsByDefaultBinding
                )
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.zoom-multipane-windows-by-default")
                .settingSourceLine(sourceLine(.zoomMultipane, title: "Zoom multipane windows"))
            } header: {
                VoiceMuxSectionHeader("Windows & Panes")
            } footer: {
                Text(
                    "tmux windows with more than one pane show one pane at a time. "
                        + "To see all of a window's panes, turn Zoom off in Panes. Other devices see "
                        + "the zoom until you end a tmux session."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Toggle("Predict typing", isOn: predictsTypingBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.predict-typing")
                    .settingSourceLine(sourceLine(.predictsTyping, title: "Predict typing"))
            } header: {
                VoiceMuxSectionHeader("Typing")
            } footer: {
                Text(
                    "On a slow connection, show what you type at the command line before the server echoes it. "
                        + "Characters not yet confirmed are underlined."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            TerminalTallTerminalSection(isOn: usesTallTerminalBinding)

            TerminalKeepScreenOnSection(isOn: keepsScreenOnBinding)

            Section {
                setupGroupRow(.keyboard)

                NavigationLink {
                    TerminalInputSurfaceSettingsView(
                        settings: inputSurfaceSettingsBinding,
                        config: tmuxServer.flatMap { model.tmuxConfigs[$0.id] },
                        shortcutStore: shortcutStore
                    )
                } label: {
                    Label {
                        LabeledContent("Toolbar & Composer") {
                            Text(tmuxSetsToolbar ? "tmux" : settings.toolbarKeys.compactSummary)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                    } icon: {
                        Image(systemName: "keyboard.badge.ellipsis")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.toolbar-keys")
                .accessibilityValue(tmuxSetsToolbar ? "Set by tmux" : settings.toolbarKeys.summary)

                NavigationLink {
                    ShortcutsSettingsView(store: shortcutStore)
                } label: {
                    Label {
                        Text("Shortcuts")
                    } icon: {
                        Image(systemName: "keyboard")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.shortcuts")

                NavigationLink {
                    ComposerHistoryView(store: ComposerHistoryStore.shared)
                } label: {
                    Label {
                        Text("Composer History")
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(VoiceMuxAccent.fill)
                    }
                }
                .accessibilityIdentifier("settings.composer-history")

                ShellHistoryLimitStepper(limit: shellHistoryLimitBinding)

                // Not offered for a server whose tmux can't run the hook (before 3.2).
                if model.offersShellHistoryHookSetUp(serverID: shellHistoryServerID) {
                    NavigationLink {
                        ShellHistorySetUpView()
                    } label: {
                        Label {
                            Text(ShellHistorySetUpView.title)
                        } icon: {
                            Image(systemName: "bolt")
                                .foregroundStyle(VoiceMuxAccent.fill)
                        }
                    }
                    .accessibilityIdentifier("settings.shell-history.setup")
                }
            } header: {
                VoiceMuxSectionHeader("Keyboard")
            } footer: {
                Text("How many of the shell's recent commands the hist key and the palette list.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            // Only a phone vibrates.
            if UIDevice.current.userInterfaceIdiom == .phone {
                Section(voiceMuxHeader: "Haptics") {
                    Toggle(isOn: vibratesForBellsAndAgentsBinding) {
                        Text("Bells and agents")
                        Text("Vibrate when a program rings the bell, or an agent needs you or finishes.")
                    }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.haptics.bells-and-agents")
                    .settingSourceLine(sourceLine(.hapticsBells, title: "Bells and agents"))

                    Toggle(isOn: vibratesForKeysAndButtonsBinding) {
                        Text("Keys and buttons")
                        Text("Vibrate when you press toolbar keys and buttons in VoiceMux.")
                    }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.haptics.keys-and-buttons")
                    .settingSourceLine(sourceLine(.hapticsKeys, title: "Keys and buttons"))
                }
                .homeListRowSurface()
            }

            Section(voiceMuxHeader: "tmux") {
                setupGroupRow(.tmux)
            }
            .homeListRowSurface()

            AgentSettingsSection(
                typesFreely: agentTypesFreelyBinding,
                leadingRow: AnyView(setupGroupRow(.voice)),
                storedConfiguration: model.agentConfiguration
            )
                .id(AgentSettingsSection.scrollAnchor)

            #if DEBUG
            AgentDeveloperSection()

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tall screen: \(settings.tallScreenFactor, format: .number.precision(.fractionLength(1)))x")
                        .monospacedDigit()
                    Slider(
                        value: tallScreenFactorBinding,
                        in: TmuxClientSizePolicy.factorRange,
                        step: 0.5
                    )
                    .tint(VoiceMuxAccent.fill)
                    // The title above is a separate text, so VoiceOver would read the slider unnamed.
                    .accessibilityLabel("Tall screen")
                    .accessibilityIdentifier("settings.debug.tall-screen-factor")
                }
            } header: {
                VoiceMuxSectionHeader("Developer: Terminal")
            } footer: {
                Text(
                    "How many times taller than the screen tmux's screen is; 1 is the screen's own size. "
                        + "VOICEMUX_TALL_SCREEN=0 turns the tall screen off."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
            #endif

            Section {
                Toggle("Allow older RSA host keys", isOn: allowInsecureRSAHostKeysBinding)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.allow-insecure-rsa")
                    .accessibilityHint(
                        "Allows legacy RSA host-key signatures using SHA-1; "
                            + "host identity is still verified."
                    )
            } header: {
                VoiceMuxSectionHeader("Security")
            } footer: {
                Text(
                    "For servers that only support ssh-rsa (SHA-1). Enabling takes effect "
                        + "immediately; disabling takes effect after restarting VoiceMux."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Button("Copy Reconnect Log") {
                    UIPasteboard.general.string = VoiceMuxReconnectLog.shared.formatted()
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.copy-reconnect-log")
                Toggle(isOn: detailedLoggingBinding) {
                    Text("Detailed Logging")
                    Text(detailedLoggingDetail)
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.detailed-logging")
                Toggle(isOn: keyboardBackdropBinding) {
                    Text("Solid Backdrop Under Keyboard")
                    Text("Experiment: covers the terminal behind the keyboard, to compare scrolling with it on and off.")
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.keyboard-solid-backdrop")
                Button("Export Logs") { exportLogs() }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.export-logs")
                    // UI tests read what the last export held: its first line and whether it has the launch.
                    .accessibilityValue(VoiceMuxLogExport.exposesSummary ? lastExportSummary : "")
                Button("Clear Logs", role: .destructive) {
                    VoiceMuxLogExport.clear()
                    VoiceMuxLog.info(.settings, "logs.cleared")
                }
                .accessibilityIdentifier("settings.clear-logs")
            } header: {
                VoiceMuxSectionHeader("Diagnostics")
            } footer: {
                Text(
                    "Export Logs saves the recent logs, from this launch and those before it, to share. They name "
                        + "sessions, but never a server’s name, address or user, and never hold terminal text, typing, "
                        + "passwords, keys or tokens."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "About") {
                NavigationLink("What's New") {
                    ChangelogView()
                }
                .accessibilityIdentifier("settings.changelog")
                NavigationLink("Acknowledgements") {
                    AcknowledgementsView()
                }
                .accessibilityIdentifier("settings.acknowledgements")
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.form")
        // On the form, like the share sheet below, and here rather than in the shell, so it shows over Settings'
        // own sheet too.
        .setupWizard($setupRun, context: setupContext, onOpenServer: { _ in setupRun = nil })
        .onAppear {
            guard setupSteps.isEmpty else { return }
            for focus in SetupFocus.allCases {
                setupSteps[focus] = SetupStepCatalog.makeStep(focus.stepID, context: setupContext)
            }
        }
        // On the form, not a row: content inside a list can be torn down, and its sheet with it.
        .sheet(item: $exportedLogs) { logs in
            VoiceMuxShareSheet(url: logs.url)
                .ignoresSafeArea()
        }
        .alert("Couldn't export the logs", isPresented: $logExportFailed) {
            Button("OK", role: .cancel) {}
        }
        .onAppear {
            settings = inspectedTerminalSettings
            PresentationLog.screen("settings")
        }
        .onDisappear { PresentationLog.closed("settings") }
        // Another server picked: its values replace the ones shown.
        .onChange(of: tmuxServer?.id) {
            settings = inspectedTerminalSettings
        }
        .onChange(of: inspectedTerminalSettings) { previousSettings, updatedSettings in
            // An edit still saving keeps what it shows. Which keys are pinned isn't shown, and an edit doesn't
            // change them here, so they don't count.
            guard Self.shown(settings) == Self.shown(previousSettings) else { return }
            settings = updatedSettings
        }
    }

    private static let defaultTypefaceTitle = "JetBrains Mono (default)"

    private var detailedLoggingBinding: Binding<Bool> {
        Binding(
            get: { detailedLoggingUntil.map { Date() < $0 } ?? false },
            set: { on in
                VoiceMuxLogSettings.shared.setDetailed(on)
                detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
                VoiceMuxLog.info(.settings, "detailedLogging.changed", ["on": on])
            }
        )
    }

    private var keyboardBackdropBinding: Binding<Bool> {
        Binding(
            get: { isKeyboardBackdropSolid },
            set: { on in GhosttyKeyboardBackdropExperiment.set(on, in: .standard) }
        )
    }

    private var detailedLoggingDetail: String {
        guard let until = detailedLoggingUntil, Date() < until else {
            return "Records more to help find a problem, for 24 hours. Never terminal text, typing or speech."
        }
        return "On until \(until.formatted(date: .omitted, time: .shortened)). Never terminal text, typing or speech."
    }

    /// Builds the export (`VoiceMuxLogExport`) and offers it in the share sheet.
    private func exportLogs() {
        do {
            let export = try VoiceMuxLogExport.make(sessions: logExportSessions())
            lastExportSummary = export.summary
            exportedLogs = ExportedLogs(url: export.url)
            VoiceMuxLog.info(.settings, "logs.exported", ["zip": export.url.pathExtension == "zip"])
        } catch {
            VoiceMuxLog.error(.settings, "logs.exportFailed", error: error)
            logExportFailed = true
        }
    }

    private static func shown(_ settings: TerminalSettings) -> TerminalSettings {
        var shown = settings
        shown.overriddenKeys = []
        return shown
    }

    /// Sets `key` and makes it this iPhone's override. Where the server's tmux config sets `key`, the value is
    /// pinned even when it is the server's own, so it stays when the server's changes.
    private func set(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        let serverID = tmuxServer?.id
        let pins = model.tmuxValueDescription(of: key, serverID: serverID) != nil
        Task {
            if pins {
                await model.pinTerminalSetting(key, serverID: serverID, mutation)
            } else {
                await model.setTerminalSettingOverride(serverID: serverID, mutation)
            }
        }
    }

    /// Edits a setting only this iPhone has, which no server's tmux config sets.
    private func setDeviceOnly(_ mutation: @escaping (inout TerminalSettings) -> Void) {
        mutation(&settings)
        Task { await model.updateTerminalSettings(mutation) }
    }

    private var typefaceBinding: Binding<TerminalFontChoice?> {
        Binding(
            get: { settings.font },
            set: { value in set(.font) { $0.font = value } }
        )
    }

    private func handleFontImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let font = try CustomFontStore.shared.importFont(from: url)
            fontImportFailed = false
            settings.importedFonts.removeAll { $0.fileName == font.fileName }
            settings.importedFonts.append(font)
            settings.font = font
            // The font joins this iPhone's list before it is chosen, and choosing it is this iPhone's choice.
            Task {
                await model.updateTerminalSettings { settings in
                    settings.importedFonts.removeAll { $0.fileName == font.fileName }
                    settings.importedFonts.append(font)
                }
                await model.pinTerminalSetting(.font, serverID: tmuxServer?.id) { $0.font = font }
            }
        } catch {
            fontImportFailed = true
        }
    }

    /// Unregisters and deletes `font`, falling back to JetBrains Mono when it was the typeface.
    private func removeImportedFont(_ font: TerminalFontChoice) {
        do {
            try CustomFontStore.shared.remove(font)
        } catch {
            VoiceMuxLog.warning(.settings, "font.removeFailed", error: error)
        }
        setDeviceOnly { settings in
            if settings.font == font { settings.font = nil }
            settings.importedFonts.removeAll { $0 == font }
        }
    }

    private var useDefaultFontBinding: Binding<Bool> {
        Binding(
            get: { settings.fontSize == nil },
            set: { useDefault in
                set(.fontSize) { $0.fontSize = useDefault ? nil : TerminalSettings.defaultExplicitFontSize }
            }
        )
    }

    /// Off, the terminal's pinched size goes (`TerminalSettings.pinchedFontSize`) and it draws at Font size again.
    private var pinchResizesTextBinding: Binding<Bool> {
        Binding(
            get: { settings.pinchResizesText },
            set: { isOn in
                setDeviceOnly { settings in
                    settings.pinchResizesText = isOn
                    if !isOn { settings.pinchedFontSize = nil }
                }
            }
        )
    }

    private var explicitFontSizeBinding: Binding<Double> {
        Binding(
            get: { Double(settings.fontSize ?? TerminalSettings.defaultExplicitFontSize) },
            set: { value in set(.fontSize) { $0.fontSize = Float32(value) } }
        )
    }

    private var themeBinding: Binding<TerminalTheme> {
        Binding(
            get: { settings.theme },
            set: { value in set(.theme) { $0.theme = value } }
        )
    }

    private var allowInsecureRSAHostKeysBinding: Binding<Bool> {
        Binding(
            get: { settings.allowInsecureRSAHostKeys },
            set: { value in setDeviceOnly { $0.allowInsecureRSAHostKeys = value } }
        )
    }

    private var zoomMultipaneWindowsByDefaultBinding: Binding<Bool> {
        Binding(
            get: { settings.zoomMultipaneWindowsByDefault },
            set: { value in set(.zoomMultipane) { $0.zoomMultipaneWindowsByDefault = value } }
        )
    }

    private var keepsScreenOnBinding: Binding<Bool> {
        Binding(
            get: { settings.keepsScreenOn },
            set: { value in setDeviceOnly { $0.keepsScreenOn = value } }
        )
    }

    private var usesTallTerminalBinding: Binding<Bool> {
        Binding(
            get: { settings.usesTallTerminal },
            set: { value in setDeviceOnly { $0.usesTallTerminal = value } }
        )
    }

    private var terminalWidthPercentBinding: Binding<Int> {
        Binding(
            get: { settings.terminalWidthPercent },
            set: { percent in
                guard percent != settings.terminalWidthPercent else { return }
                setDeviceOnly { $0.terminalWidthPercent = percent }
            }
        )
    }

    private var shellHistoryLimitBinding: Binding<Int> {
        Binding(
            get: { settings.shellHistoryLimit },
            set: { value in setDeviceOnly { $0.shellHistoryLimit = value } }
        )
    }

    #if DEBUG
    private var tallScreenFactorBinding: Binding<Double> {
        Binding(
            get: { settings.tallScreenFactor },
            set: { value in
                guard value != settings.tallScreenFactor else { return }
                setDeviceOnly { $0.tallScreenFactor = value }
            }
        )
    }
    #endif

    private var predictsTypingBinding: Binding<Bool> {
        Binding(
            get: { settings.predictsTyping },
            set: { value in set(.predictsTyping) { $0.predictsTyping = value } }
        )
    }

    private var vibratesForBellsAndAgentsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForBellsAndAgents },
            set: { value in set(.hapticsBells) { $0.vibratesForBellsAndAgents = value } }
        )
    }

    private var agentTypesFreelyBinding: Binding<Bool> {
        Binding(
            get: { settings.agentTypesFreely },
            set: { value in setDeviceOnly { $0.agentTypesFreely = value } }
        )
    }

    private var vibratesForKeysAndButtonsBinding: Binding<Bool> {
        Binding(
            get: { settings.vibratesForKeysAndButtons },
            set: { value in set(.hapticsKeys) { $0.vibratesForKeysAndButtons = value } }
        )
    }

    /// Whether the inspected server sets its own toolbar, which this iPhone's toolbar keys then don't apply to.
    private var tmuxSetsToolbar: Bool {
        tmuxServer.flatMap { model.tmuxConfigs[$0.id] }?.definesAny(.toolbar) == true
    }

    /// The toolbar's and composer row's lists, which only this iPhone has: an edit saves just those.
    private var inputSurfaceSettingsBinding: Binding<TerminalSettings> {
        Binding(
            get: { settings },
            set: { value in
                setDeviceOnly {
                    $0.toolbarKeys = value.toolbarKeys
                    $0.toolbarAdditions = value.toolbarAdditions
                    $0.composerAdditions = value.composerAdditions
                    $0.composerBase = value.composerBase
                }
            }
        )
    }
}
