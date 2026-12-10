import Observation
import SwiftUI

/// Settings' Keyboard & Toolbar group as a focused wizard: the toolbar's keys, the composer row, then the menus, each
/// over a live preview of what it changes. The full wizard would show only the keys page.
@Observable @MainActor final class KeyboardSetupStep: SetupStep {
    enum Page: String, CaseIterable {
        case keys, composer, menus
    }

    /// A choice in the Menus page's Preview picker.
    struct PreviewChoice: Identifiable {
        let title: String
        let menu: SetupPreviewMenu
        var id: String { title }
    }

    let id = SetupStepID.keyboard
    let title = "Keyboard & Toolbar"
    let settingsRowTitle = "Choose your keys…"
    var settingsBadge: String? { nil }
    var canSkip: Bool { true }

    @ObservationIgnored private let context: SetupContext

    init(context: SetupContext) {
        self.context = context
    }

    func pageCount(in mode: SetupMode) -> Int { mode == .full ? 1 : Page.allCases.count }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        let page = Page.allCases[min(index, pageCount(in: mode) - 1)]
        let isLast = index >= pageCount(in: mode) - 1
        return SetupPage(
            identifier: "setup.page.keyboard.\(page.rawValue)",
            content: AnyView(KeyboardSetupPage(context: context, page: page)),
            primary: isLast && mode == .focused
                ? SetupButton(title: "Done") { actions.finishStep() }
                : SetupButton(title: "Next") { isLast ? actions.finishStep() : actions.next() }
        )
    }

    func doneSummary() -> String {
        context.model.setupShownSettings.toolbarKeys.compactSummary
    }

    /// The notes the key pages show under the chips.
    static func notes(for writer: some SetupSettingsWriting) -> [String] {
        [SetupLookRules.toolbarNote(tmuxSetsToolbar: writer.setupTmuxSetsToolbar)].compactMap { $0 }
    }

    /// The keys page's preview: the history menu open on the hist key, or the toolbar alone without one, so taking
    /// hist off visibly closes the menu.
    static func keysPreviewParts(_ keys: TerminalToolbarKeys) -> SetupPreviewParts {
        keys.values.contains(.history) ? [.toolbar, .menu] : [.toolbar]
    }

    /// History, then the first two of the server's menus by name.
    static func previewMenus(_ menus: [String: TmuxMenu]) -> [PreviewChoice] {
        let tmux = menus.values.sorted { $0.name < $1.name }.prefix(2).map { PreviewChoice(title: $0.label, menu: .tmux($0)) }
        return [PreviewChoice(title: "History", menu: .sample)] + tmux
    }
}

private struct KeyboardSetupPage: View {
    let context: SetupContext
    let page: KeyboardSetupStep.Page
    @State private var previewTitle = "History"

    var body: some View {
        let model = context.model
        switch page {
        case .keys:
            SetupLookPage(context: context, title: "Toolbar keys") { settings in
                SetupLivePreview(
                    settings: settings, parts: KeyboardSetupStep.keysPreviewParts(settings.toolbarKeys), menu: .sample
                )
                SetupToolbarKeyChips(writer: model)
                ForEach(KeyboardSetupStep.notes(for: model), id: \.self) { SetupFootnote($0) }
            }
        case .composer:
            SetupLookPage(context: context, title: "Composer row") { settings in
                SetupLivePreview(settings: settings, parts: [.composer])
                SetupComposerRowChips(writer: model)
                SetupFootnote("Shown under the composer's text, after +.")
            }
        case .menus:
            SetupLookPage(context: context, title: "Menus") { settings in
                let choices = KeyboardSetupStep.previewMenus(
                    model.settingsServerID.flatMap { model.tmuxConfigs[$0] }?.menus ?? [:]
                )
                let chosen = choices.first { $0.title == previewTitle } ?? choices[0]
                SetupLivePreview(settings: settings, parts: [.toolbar, .menu], menu: chosen.menu)
                if choices.count > 1 {
                    Picker("Preview", selection: $previewTitle) {
                        ForEach(choices) { Text($0.title).tag($0.title) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("setup.menus.preview")
                }
                VStack(alignment: .leading, spacing: 8) {
                    SetupSectionLabel("HISTORY MENU · LAST \(settings.shellHistoryLimit)")
                    SetupHistoryLimitControl(writer: model)
                }
                SetupFootnote("Menus of aliases come from tmux (@voicemux-menu-<name>) with the plugin.")
            }
        }
    }
}
