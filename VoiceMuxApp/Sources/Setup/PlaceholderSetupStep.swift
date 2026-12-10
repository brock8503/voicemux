import Observation
import SwiftUI

/// A step not built yet: one page saying so, and Continue. Each lane replaces its own in `SetupStepCatalog`.
@Observable @MainActor final class PlaceholderSetupStep: SetupStep {
    let id: SetupStepID
    let title: String
    let settingsRowTitle: String
    var settingsBadge: String? { nil }
    var canSkip: Bool { true }

    init(id: SetupStepID, title: String, settingsRowTitle: String) {
        self.id = id
        self.title = title
        self.settingsRowTitle = settingsRowTitle
    }

    func pageCount(in mode: SetupMode) -> Int { 1 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(
            identifier: "setup.page.\(id.rawValue).placeholder",
            content: AnyView(
                SetupPageHeading(systemImage: "hammer", title: title, subtitle: "Coming soon.")
            ),
            primary: SetupButton(title: "Continue") { actions.finishStep() }
        )
    }

    func doneSummary() -> String { title }
}
