import Foundation

/// Which class builds each step. Each lane replaces its own step's line here and touches no other setup file.
enum SetupStepCatalog {
    @MainActor static func makeStep(_ id: SetupStepID, context: SetupContext) -> any SetupStep {
        switch id {
        case .server:
            PlaceholderSetupStep(id: .server, title: "Server", settingsRowTitle: "Set up a server…")
        case .voice:
            PlaceholderSetupStep(id: .voice, title: "Voice", settingsRowTitle: "Set up voice…")
        case .tour:
            PlaceholderSetupStep(id: .tour, title: "Tour", settingsRowTitle: "Take the tour…")
        case .appearance:
            PlaceholderSetupStep(id: .appearance, title: "Look", settingsRowTitle: "Tune the look…")
        case .terminal:
            PlaceholderSetupStep(id: .terminal, title: "Terminal", settingsRowTitle: "Tune the look…")
        case .keyboard:
            PlaceholderSetupStep(id: .keyboard, title: "Keyboard & Toolbar", settingsRowTitle: "Choose your keys…")
        case .tmuxPlugin:
            PlaceholderSetupStep(id: .tmuxPlugin, title: "tmux plugin", settingsRowTitle: "Install the plugin…")
        }
    }

    /// The full wizard's steps, in order.
    @MainActor static func fullSteps(context: SetupContext) -> [any SetupStep] {
        SetupStepID.fullOrder.map { makeStep($0, context: context) }
    }

    /// The run a group's Settings row starts, with the step the row shows, or a new one.
    @MainActor static func focusedRun(
        _ focus: SetupFocus, step: (any SetupStep)? = nil, context: SetupContext
    ) -> SetupRun {
        SetupRun(kind: .focused(focus), steps: [step ?? makeStep(focus.stepID, context: context)], progress: .current)
    }

    /// The run Settings' "Run setup again" starts: the full wizard from step 1, without Welcome.
    @MainActor static func againRun(context: SetupContext) -> SetupRun {
        SetupRun(kind: .again, steps: fullSteps(context: context), progress: .current, startingAt: .server)
    }
}
