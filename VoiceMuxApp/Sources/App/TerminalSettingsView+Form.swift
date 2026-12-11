import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension TerminalSettingsView {
    var form: some View {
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
}
