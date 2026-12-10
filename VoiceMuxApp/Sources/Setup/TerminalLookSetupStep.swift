import Observation
import SwiftUI

/// Settings' Terminal group as a focused wizard: the theme, the text size, then the screen. The full wizard would
/// show only the theme page; Make it yours covers it there.
@Observable @MainActor final class TerminalLookSetupStep: SetupStep {
    enum Page: String, CaseIterable {
        case theme, text, screen
    }

    let id = SetupStepID.terminal
    let title = "Terminal"
    let settingsRowTitle = "Tune the look…"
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
            identifier: "setup.page.terminal.\(page.rawValue)",
            content: AnyView(TerminalLookSetupPage(context: context, page: page)),
            primary: isLast && mode == .focused
                ? SetupButton(title: "Done") { actions.finishStep() }
                : SetupButton(title: "Next") { isLast ? actions.finishStep() : actions.next() },
            scrollsItself: true
        )
    }

    func doneSummary() -> String {
        SetupLookRules.lookSummary(context.model.setupShownSettings)
    }
}

private struct TerminalLookSetupPage: View {
    let context: SetupContext
    let page: TerminalLookSetupStep.Page

    var body: some View {
        let model = context.model
        let bindings = SetupLookBindings(writer: model)
        switch page {
        case .theme:
            SetupLookForm(context: context, systemImage: "paintpalette", title: "Theme", preview: [.terminal]) { _ in
                Section(voiceMuxHeader: "Theme") {
                    TerminalThemePicker(selection: bindings.theme)
                        .settingSourceLine(SetupSettingSourceLine(model: model, key: .theme, title: "Theme"))
                }
                .homeListRowSurface()
            }
        case .text:
            SetupLookForm(context: context, systemImage: "textformat.size", title: "Text size", preview: [.terminal]) { settings in
                Section(voiceMuxHeader: "Font") {
                    TerminalFontSizeRows(
                        fontSize: settings.fontSize,
                        useDefault: bindings.useDefaultFontSize,
                        explicitSize: bindings.explicitFontSize,
                        sourceLine: SetupSettingSourceLine(model: model, key: .fontSize, title: "Font size")
                    )
                    TerminalPinchToggle(isOn: bindings.pinchResizesText)
                }
                .homeListRowSurface()
            }
        case .screen:
            SetupLookForm(context: context, systemImage: "iphone", title: "Screen", preview: nil) { _ in
                TerminalWidthSection(percent: bindings.terminalWidthPercent, screenColumns: model.focusedScreenColumns)
                TerminalTallTerminalSection(isOn: bindings.usesTallTerminal)
                TerminalKeepScreenOnSection(isOn: bindings.keepsScreenOn)
            }
        }
    }
}
