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
            primary: SetupButton(title: "Next") { actions.finishStep() }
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
        SetupLookPage(
            context: context,
            title: "Make it yours",
            subtitle: "Change anything here and watch the preview. All of it lives in Settings, or in tmux with the plugin."
        ) { settings in
            SetupLivePreview(settings: settings, parts: .all, menu: .sample)
            VStack(alignment: .leading, spacing: 8) {
                SetupSectionLabel("THEME")
                SetupThemeChips(writer: model)
            }
            VStack(alignment: .leading, spacing: 8) {
                SetupSectionLabel(SetupLookRules.fontSizeLabel(settings.fontSize))
                SetupFontSizeControl(writer: model)
            }
            VStack(alignment: .leading, spacing: 8) {
                SetupSectionLabel("TOOLBAR KEYS")
                SetupToolbarKeyChips(writer: model)
                if let note = SetupLookRules.toolbarNote(tmuxSetsToolbar: model.setupTmuxSetsToolbar) {
                    SetupFootnote(note)
                }
            }
            SetupSettingsNote("Also: per-app keyboards, aliases, composer row, keep screen on, links at rest.")
        }
    }
}
