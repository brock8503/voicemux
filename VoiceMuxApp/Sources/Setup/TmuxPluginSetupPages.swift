import SwiftUI

/// The tmux plugin step's page content. The full wizard shows it all on one page; the focused wizard splits it
/// into the check, the change and the result.
struct TmuxPluginSetupContent: View {
    enum Section: String {
        case full = "install"
        case check, change, result
    }

    let step: TmuxPluginSetupStep
    let section: Section

    @Environment(\.voicemuxAppTheme) private var appTheme
    private var theme: TerminalTheme { appTheme ?? VoiceMuxAccent.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading
            if section == .full || section == .check {
                serverPicker
                status
                if let note = step.noteText {
                    Text(note)
                        .font(VoiceMuxFont.font(.body))
                        .accessibilityIdentifier("setup.tmuxPlugin.note")
                }
            }
            if section == .full || section == .change {
                changeBox
            }
            if section != .result, let failure = step.failureText {
                failureRow(failure)
            }
            if section == .full || section == .result {
                resultRows
            }
        }
        // Again when step 1 connects a server after the page first showed (the user went Back to it).
        .task(id: step.runConnectedServerID) { step.checkIfNeeded() }
        .confirmationDialog(
            "Change \(step.change?.configPath ?? "the tmux config") on \(step.serverName)?",
            isPresented: Binding(get: { step.isConfirming }, set: { step.isConfirming = $0 }),
            titleVisibility: .visible
        ) {
            Button("Back Up and Install") { step.startInstall() }
                .accessibilityIdentifier("setup.tmuxPlugin.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("VoiceMux backs it up first, then adds the lines shown and runs the commands.")
        }
    }

    @ViewBuilder private var heading: some View {
        switch section {
        case .full, .check:
            SetupPageHeading(
                systemImage: "square.on.square",
                title: "The tmux plugin",
                subtitle: "Lets tmux set VoiceMux’s theme, keys and menus, so they follow you to every phone."
            )
        case .change:
            SetupPageHeading(systemImage: "doc.text", title: "The change")
        case .result:
            SetupPageHeading(systemImage: "checkmark.circle", title: "Installed")
        }
    }

    @ViewBuilder private var serverPicker: some View {
        if step.servers.count > 1 {
            Menu {
                ForEach(step.servers) { server in
                    Button(server.displayName) { step.selectServer(server.id) }
                }
            } label: {
                HStack {
                    Text("On \(step.serverName)")
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .font(VoiceMuxFont.font(.body, weight: .semibold))
                .foregroundStyle(VoiceMuxAccent.fill)
            }
            .disabled(!step.canChangeServer)
            .accessibilityIdentifier("setup.tmuxPlugin.server")
        }
    }

    @ViewBuilder private var status: some View {
        if step.phase == .checking {
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking \(step.serverName)…").foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("setup.tmuxPlugin.status")
        } else if let probe = step.probe {
            let installed = step.phase == .ready(.installed) || step.resultLines.isEmpty == false
            codeBox {
                statusLine(
                    ok: probe.hasTPM,
                    probe.hasTPM ? "TPM found in \(probe.pluginsDir)/tpm" : "TPM not found"
                )
                statusLine(
                    ok: installed,
                    installed ? "tmux-voicemux-plugin installed" : "tmux-voicemux-plugin not installed"
                )
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("setup.tmuxPlugin.status")
        }
    }

    private func statusLine(ok: Bool, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(ok ? "✓" : "•").foregroundStyle(theme.paletteColor(ok ? 2 : 3))
            Text(text)
        }
    }

    /// The exact lines and commands, while there's something to install.
    @ViewBuilder private var changeBox: some View {
        if let change = step.change, showsChange {
            VStack(alignment: .leading, spacing: 10) {
                Text(changeSentence(change))
                    .font(VoiceMuxFont.font(.body))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                codeBox {
                    ForEach(Array(change.addedLines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("+").foregroundStyle(theme.paletteColor(2))
                            Text(line)
                        }
                    }
                    if let context = change.contextLine {
                        Text("  \(context)").foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    ForEach(Array(change.commands.enumerated()), id: \.offset) { _, command in
                        Text(command)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("setup.tmuxPlugin.change")
                if section == .full, change.method == .tpm {
                    Text("No TPM? It clones the plugin and adds a run-shell line instead, shown here before anything is written.")
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
        } else if case .ready(.cannot(.configTooLarge)) = step.phase {
            codeBox { Text(TmuxPluginSource.pluginLine) }
                .accessibilityIdentifier("setup.tmuxPlugin.change")
        }
    }

    private var showsChange: Bool {
        switch step.phase {
        case .ready(.install), .installing, .installFailed: true
        default: false
        }
    }

    private func changeSentence(_ change: TmuxPluginChange) -> String {
        if change.addedLines.isEmpty {
            return "The plugin line is already in \(change.configPath). VoiceMux will run:"
        }
        return switch change.method {
        case .tpm: "VoiceMux will add this line to \(change.configPath) (backed up first) and run TPM’s install:"
        case .direct: "VoiceMux will clone the plugin, add this line to \(change.configPath) (backed up first) and load it:"
        }
    }

    private func failureRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.paletteColor(1))
                .accessibilityHidden(true)
            Text(text).font(VoiceMuxFont.font(.body))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("setup.tmuxPlugin.failure")
    }

    @ViewBuilder private var resultRows: some View {
        let lines = step.resultLines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(lines, id: \.self) { line in
                    Text(line).font(VoiceMuxFont.font(.body))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("setup.tmuxPlugin.result")
        }
    }

    private func codeBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(VoiceMuxAppPalette.homeRowSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
