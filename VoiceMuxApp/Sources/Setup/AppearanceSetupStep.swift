import Observation
import SwiftUI

/// Step 4, Make it yours: the theme, the font size and the toolbar keys on one page, over a live preview of the
/// terminal, the composer and the toolbar with its history menu open. Every change applies at once.
@Observable @MainActor final class AppearanceSetupStep: SetupStep {
    let id = SetupStepID.appearance
    let title = "Look"
    let settingsRowTitle = "Tune the look…"
    var settingsBadge: String? { nil }
    var canSkip: Bool { true }

    @ObservationIgnored private let context: SetupContext

    init(context: SetupContext) {
        self.context = context
    }

    func pageCount(in mode: SetupMode) -> Int { 1 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(
            identifier: "setup.page.appearance.look",
            content: AnyView(AppearanceSetupPage(context: context)),
            primary: SetupButton(title: "Next") { actions.finishStep() },
            scrollsItself: true
        )
    }

    func doneSummary() -> String {
        SetupLookRules.lookSummary(context.model.setupShownSettings)
    }
}

private struct AppearanceSetupPage: View {
    let context: SetupContext

    var body: some View {
        let model = context.model
        let bindings = SetupLookBindings(writer: model)
        SetupLookForm(
            context: context,
            systemImage: "paintpalette",
            title: "Make it yours",
            subtitle: "Change anything here and watch the preview. All of it lives in Settings, or in tmux with the plugin.",
            preview: .all
        ) { settings in
            Section(voiceMuxHeader: "Theme") {
                TerminalThemePicker(selection: bindings.theme)
                    .settingSourceLine(SetupSettingSourceLine(model: model, key: .theme, title: "Theme"))
            }
            .homeListRowSurface()

            Section(voiceMuxHeader: "Font") {
                TerminalFontSizeRows(
                    fontSize: settings.fontSize,
                    useDefault: bindings.useDefaultFontSize,
                    explicitSize: bindings.explicitFontSize,
                    sourceLine: SetupSettingSourceLine(model: model, key: .fontSize, title: "Font size")
                )
            }
            .homeListRowSurface()

            TerminalToolbarKeysSections(
                settings: bindings.inputLists,
                header: "Toolbar keys",
                footer: [
                    SetupLookRules.toolbarNote(tmuxSetsToolbar: model.setupTmuxSetsToolbar),
                    "Also in Settings: per-app keyboards, aliases, composer row, keep screen on, links at rest.",
                ].compactMap(\.self).joined(separator: " ")
            )
        }
    }
}
