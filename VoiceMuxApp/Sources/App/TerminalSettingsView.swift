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
    var model: VoiceMuxRootModel
    let shortcutStore: ShortcutStore
    /// The server picked in the header for this visit; nil until one is, when the model's choice applies.
    @State private var pickedServerID: UUID?
    /// The settings shown, which follow the model's but change at once as they are edited, before the save.
    @State var settings: TerminalSettings
    @State var isImportingFont = false
    @State var fontImportFailed = false
    /// Settings' Detailed Logging, which records debug lines for 24 hours (`VoiceMuxLogSettings`).
    @State var detailedLoggingUntil = VoiceMuxLogSettings.shared.detailedUntil
    /// Settings' "Solid Backdrop Under Keyboard" experiment (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) var isKeyboardBackdropSolid = false
    /// Settings' "Prepare microphone early" experiment (`GhosttyMicrophoneEarly`).
    @AppStorage(GhosttyMicrophoneEarly.defaultsKey) var preparesMicrophoneEarly = false
    @Environment(\.logExportSessions) var logExportSessions
    /// The exported log file the share sheet offers, nil when it's closed.
    @State var exportedLogs: ExportedLogs?
    @State var lastExportSummary = ""
    /// A wizard started from here: Settings presents its own, so it shows over Settings' sheet too.
    @State var setupRun: SetupRun?
    /// Each group's focused-setup step, made as Settings first shows.
    @State var setupSteps: [SetupFocus: any SetupStep] = [:]

    struct ExportedLogs: Identifiable {
        let url: URL
        var id: URL { url }
    }

    static let fontContentTypes: [UTType] = ["otf", "ttf"].compactMap { UTType(filenameExtension: $0) }

    /// Opens scrolled to the agent's section, for the drawer's set-up hint.
    private let opensAtAgent: Bool
    /// Closes Settings shown as a sheet, from its Done; nil when it is pushed, where Back closes it.
    let onDone: (() -> Void)?
    /// What leaving would lose, from the Agent section: Done and Back ask first while it is set.
    @State var unsavedProblem: String?
    @State var isAskingToLeave = false
    @State var pageLeaving = SettingsPageLeaving()
    @Environment(\.dismiss) var dismissSettings

    init(
        model: VoiceMuxRootModel,
        shortcutStore: ShortcutStore,
        opensAtAgent: Bool = false,
        onDone: (() -> Void)? = nil
    ) {
        self.model = model
        self.shortcutStore = shortcutStore
        self.opensAtAgent = opensAtAgent
        self.onDone = onDone
        _settings = State(initialValue: model.effectiveTerminalSettings(serverID: model.defaultTmuxInspectedServerID))
    }

    /// The servers the header can pick from: each whose tmux config applies and sets something for VoiceMux.
    private var tmuxServers: [SavedServer] {
        model.tmuxInspectableServers
    }

    /// The server whose tmux config the screen shows: the one picked, else the model's choice. A server with no
    /// `@voicemux-*` options leaves Settings as it is on every other server.
    var tmuxServer: SavedServer? {
        let servers = tmuxServers
        if let picked = servers.first(where: { $0.id == pickedServerID }) { return picked }
        return model.defaultTmuxInspectedServerID.flatMap { id in servers.first { $0.id == id } }
    }

    /// The server whose shell history Settings speaks for: the inspected one, else the one on screen.
    var shellHistoryServerID: UUID? {
        tmuxServer?.id ?? model.settingsServerID
    }

    /// The settings of the inspected server's sessions, or this iPhone's with none.
    var inspectedTerminalSettings: TerminalSettings {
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
    func sourceLine(_ key: TerminalSettingKey, title: String) -> some View {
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
    var tmuxConfigSection: some View {
        if let server = tmuxServer {
            let config = model.tmuxConfigs[server.id]
            let problems = model.tmuxConfigProblems(serverID: server.id)
            let warning = model.tmuxConfigReads.warning(serverID: server.id)
            let summary = Self.tmuxProblemsSummary(problems.count, of: model.tmuxConfigReads.copy(serverID: server.id))
            Section {
                tmuxServerHeader(server)
                if let warning {
                    tmuxConfigReadWarning(warning, serverID: server.id)
                }
                if config?.isNewerSchema == true {
                    Text(TmuxConfigProblemsView.newerSchemaMessage)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(ErrorSeverity.warning.text)
                        .accessibilityIdentifier("settings.tmux.newer-schema")
                }
                NavigationLink {
                    TmuxConfigProblemsView(problems: problems, isNewerSchema: config?.isNewerSchema == true)
                } label: {
                    LabeledContent("tmux config") {
                        Text(summary.shown)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
                .accessibilityValue(summary.spoken)
                .accessibilityIdentifier("settings.tmuxProblems")
            } footer: {
                Text("Settings you change here stay on this iPhone and win over the server's.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
    }

    var themePicker: some View {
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
        .askingBeforeLeaving(self)
    }

    var setupContext: SetupContext {
        SetupContext(model: model, shortcutStore: shortcutStore, environment: VoiceMuxProcessEnvironment.current)
    }

    /// A group's row, once its step is made: made once per Settings, not on every redraw.
    @ViewBuilder
    func setupGroupRow(_ focus: SetupFocus) -> some View {
        if let step = setupSteps[focus] {
            SetupGroupRow(focus: focus, step: step) {
                setupRun = SetupStepCatalog.focusedRun(focus, step: step, context: setupContext)
            }
        }
    }

    static let defaultTypefaceTitle = "JetBrains Mono (default)"
}
