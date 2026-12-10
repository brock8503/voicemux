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
                : SetupButton(title: "Next") { isLast ? actions.finishStep() : actions.next() }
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
        switch page {
        case .theme:
            SetupLookPage(context: context, title: "Theme") { settings in
                SetupLivePreview(settings: settings, parts: [.terminal])
                SetupThemeChips(writer: model)
            }
        case .text:
            SetupLookPage(context: context, title: "Text size") { settings in
                SetupLivePreview(settings: settings, parts: [.terminal])
                VStack(alignment: .leading, spacing: 8) {
                    SetupSectionLabel(SetupLookRules.fontSizeLabel(settings.fontSize))
                    SetupFontSizeControl(writer: model)
                }
                Toggle(isOn: Binding(
                    get: { settings.pinchResizesText },
                    set: { SetupLookEdits.setPinchResizesText($0, writer: model) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pinch to resize text")
                        SetupFootnote(settings.pinchResizesText
                            ? "Pinching the terminal changes its text size. Zoom panes from the menu."
                            : "Pinching the terminal zooms in and out of panes.")
                    }
                }
                .accessibilityIdentifier("setup.pinch")
            }
        case .screen:
            SetupLookPage(context: context, title: "Screen") { settings in
                Toggle("Keep screen on", isOn: Binding(
                    get: { settings.keepsScreenOn },
                    set: { SetupLookEdits.setKeepsScreenOn($0, writer: model) }
                ))
                .accessibilityIdentifier("setup.keep-screen-on")
                Toggle("Tall terminal", isOn: Binding(
                    get: { settings.usesTallTerminal },
                    set: { SetupLookEdits.setUsesTallTerminal($0, writer: model) }
                ))
                .accessibilityIdentifier("setup.tall-terminal")
                VStack(alignment: .leading, spacing: 8) {
                    SetupSectionLabel("TERMINAL WIDTH · \(settings.terminalWidthPercent)%")
                    Slider(
                        value: Binding(
                            get: { Double(settings.terminalWidthPercent) },
                            set: { SetupLookEdits.setTerminalWidthPercent(Int($0.rounded()), writer: model) }
                        ),
                        in: Double(TerminalSettings.terminalWidthPercentRange.lowerBound)
                            ... Double(TerminalSettings.terminalWidthPercentRange.upperBound),
                        step: Double(TerminalSettings.terminalWidthPercentStep)
                    )
                    .accessibilityLabel("Terminal width")
                    .accessibilityIdentifier("setup.terminal-width")
                    .accessibilityValue("\(settings.terminalWidthPercent)%")
                    SetupFootnote("Wider than the screen, the terminal scrolls left and right, and swiping no longer switches windows.")
                }
            }
        }
    }
}
