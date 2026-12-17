import SwiftUI

extension TerminalSettingsView {
    /// The Font section: typeface, imports, size and pinch.
    @ViewBuilder
    var fontSection: some View {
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
                    .foregroundStyle(ErrorSeverity.error.text)
            }
        }
        .homeListRowSurface()
        .fileImporter(
            isPresented: $isImportingFont,
            allowedContentTypes: Self.fontContentTypes,
            onCompletion: handleFontImport
        )
    }

    /// The Windows & Panes section.
    @ViewBuilder
    var windowsSection: some View {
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
    }

    /// The Typing section.
    @ViewBuilder
    var typingSection: some View {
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
    }

    /// The Keyboard section: toolbar and composer, shortcuts, and history.
    @ViewBuilder
    var keyboardSection: some View {
        Section {
            setupGroupRow(.keyboard)

            NavigationLink {
                TerminalInputSurfaceSettingsView(
                    settings: inputSurfaceSettingsBinding,
                    config: tmuxServer.flatMap { model.tmuxConfigs[$0.id] },
                    shortcutStore: shortcutStore
                )
            } label: {
                VoiceMuxSettingsLinkLabel(
                    title: "Toolbar & Composer", systemImage: "keyboard.badge.ellipsis",
                    value: tmuxSetsToolbar ? "tmux" : settings.toolbarKeys.compactSummary
                )
            }
            .accessibilityIdentifier("settings.toolbar-keys")
            .accessibilityValue(tmuxSetsToolbar ? "Set by tmux" : settings.toolbarKeys.summary)

            NavigationLink {
                ShortcutsSettingsView(store: shortcutStore)
            } label: {
                VoiceMuxSettingsLinkLabel(title: "Shortcuts", systemImage: "keyboard")
            }
            .accessibilityIdentifier("settings.shortcuts")

            NavigationLink {
                ComposerHistoryView(store: ComposerHistoryStore.shared)
            } label: {
                VoiceMuxSettingsLinkLabel(title: "Composer History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("settings.composer-history")

            ShellHistoryLimitStepper(limit: shellHistoryLimitBinding)

            // Not offered for a server whose tmux can't run the hook (before 3.2).
            if model.offersShellHistoryHookSetUp(serverID: shellHistoryServerID) {
                NavigationLink {
                    ShellHistorySetUpView()
                } label: {
                    VoiceMuxSettingsLinkLabel(title: ShellHistorySetUpView.title, systemImage: "bolt")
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
    }

    /// The Haptics section, on a phone only.
    @ViewBuilder
    var hapticsSection: some View {
        // Only a phone vibrates.
        if UIDevice.current.userInterfaceIdiom == .phone {
            Section(voiceMuxHeader: "Haptics") {
                Toggle(isOn: vibratesForBellsAndAgentsBinding) {
                    Text("Bells and agents")
                    Text("Vibrate when a program rings the bell, or an agent needs you or finishes.")
                        .voicemuxToggleSubtitle()
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.haptics.bells-and-agents")
                .settingSourceLine(sourceLine(.hapticsBells, title: "Bells and agents"))

                Toggle(isOn: vibratesForKeysAndButtonsBinding) {
                    Text("Keys and buttons")
                    Text("Vibrate when you press toolbar keys and buttons in VoiceMux.").voicemuxToggleSubtitle()
                }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.haptics.keys-and-buttons")
                .settingSourceLine(sourceLine(.hapticsKeys, title: "Keys and buttons"))
            }
            .homeListRowSurface()
        }
    }

    #if DEBUG
    /// The developer section for the tall screen, in debug builds.
    @ViewBuilder
    var developerTerminalSection: some View {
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
    }
    #endif

    /// The Security section.
    @ViewBuilder
    var securitySection: some View {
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
    }

    /// The Diagnostics section: logs.
    @ViewBuilder
    var diagnosticsSection: some View {
        Section {
            Button("Copy Reconnect Log") {
                UIPasteboard.general.string = VoiceMuxReconnectLog.shared.formatted()
            }
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("settings.copy-reconnect-log")
            Toggle(isOn: detailedLoggingBinding) {
                Text("Detailed Logging")
                Text(detailedLoggingDetail).voicemuxToggleSubtitle()
            }
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("settings.detailed-logging")
            Toggle(isOn: keyboardBackdropBinding) {
                Text("Solid Backdrop Under Keyboard")
                Text("Experiment: covers the terminal behind the keyboard, to compare scrolling with it on and off.")
                    .voicemuxToggleSubtitle()
            }
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("settings.keyboard-solid-backdrop")
            Toggle(isOn: microphoneEarlyBinding) {
                Text("Prepare microphone early (experimental)")
                Text(
                    "Gets the microphone ready as soon as you touch the mic button, so dictation starts faster."
                )
                .voicemuxToggleSubtitle()
            }
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("settings.prepare-microphone-early")
            NavigationLink {
                ComposerSpeechModelSettingsView()
            } label: {
                ComposerSpeechModelRowLabel()
            }
            .accessibilityIdentifier("settings.speechModel")
            Button("Export Logs") { exportLogs() }
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.export-logs")
                // UI tests read what the last export held: its first line and whether it has the launch.
                .accessibilityValue(VoiceMuxLogExport.exposesSummary ? lastExportSummary : "")
            ConfirmedDestructiveButton(
                title: "Clear Logs", question: "Clear the logs?", confirm: "Clear",
                identifier: "settings.clear-logs"
            ) {
                VoiceMuxLogExport.clear()
                VoiceMuxLog.info(.settings, "logs.cleared")
            }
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
    }

    /// The About section.
    @ViewBuilder
    var aboutSection: some View {
        Section(voiceMuxHeader: "About") {
            NavigationLink("What's New") {
                ChangelogView()
            }
            .accessibilityIdentifier("settings.changelog")
            NavigationLink {
                AcknowledgementsView()
            } label: {
                // One word: on one line at the largest sizes rather than broken mid-word, as
                // VoiceMuxSettingsLinkLabel keeps its one-word titles. Sixteen letters need more room than
                // those: at 80% the word was still cut to "Acknowledgemen…", so it may shrink to 65%.
                Text("Acknowledgements")
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .accessibilityIdentifier("settings.acknowledgements")
        }
        .homeListRowSurface()
    }
}
