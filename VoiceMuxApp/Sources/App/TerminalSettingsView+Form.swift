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

            fontSection

            TerminalWidthSection(percent: terminalWidthPercentBinding, screenColumns: model.focusedScreenColumns)

            Section(voiceMuxHeader: "Theme") {
                themePicker
                    .settingSourceLine(sourceLine(.theme, title: "Theme"))

                TerminalMiniPreview(settings: settings)
                    .accessibilityIdentifier("settings.theme.preview")
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
            }
            .homeListRowSurface()

            windowsSection

            typingSection

            TerminalTallTerminalSection(isOn: usesTallTerminalBinding)

            TerminalKeepScreenOnSection(isOn: keepsScreenOnBinding)

            keyboardSection

            hapticsSection

            Section(voiceMuxHeader: "tmux") {
                setupGroupRow(.tmux)
            }
            .homeListRowSurface()

            AgentSettingsSection(
                typesFreely: agentTypesFreelyBinding,
                leadingRow: AnyView(setupGroupRow(.voice)),
                storedConfiguration: model.agentConfiguration,
                configurationUnreadable: model.agentConfigurationUnreadable,
                tryReading: { Task { await model.reloadAgentConfiguration() } },
                unsavedProblem: $unsavedProblem
            )
                .id(AgentSettingsSection.scrollAnchor)

            #if DEBUG
            AgentDeveloperSection()

            developerTerminalSection
            #endif

            securitySection

            diagnosticsSection

            aboutSection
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
