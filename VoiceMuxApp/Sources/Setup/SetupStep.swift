import Observation
import SwiftUI

/// Every step, in the full wizard or alone as a group's focused wizard.
enum SetupStepID: String, CaseIterable, Codable, Sendable {
    case server, voice, tour, appearance, terminal, keyboard, tmuxPlugin

    /// The full wizard's steps, in order, numbered 1 to 5; Done is 6.
    static let fullOrder: [SetupStepID] = [.server, .voice, .tour, .appearance, .tmuxPlugin]
}

/// A Settings group's focused wizard and the step it runs.
enum SetupFocus: String, CaseIterable, Sendable {
    case server, voice, terminal, keyboard, tmux

    var stepID: SetupStepID {
        switch self {
        case .server: .server
        case .voice: .voice
        case .terminal: .terminal
        case .keyboard: .keyboard
        case .tmux: .tmuxPlugin
        }
    }
}

enum SetupMode: Equatable, Sendable {
    case full, focused
}

enum SetupOutcome: String, Codable, Sendable {
    case done, skipped
}

/// One step. Conformers are `@Observable` final classes: the shell lays out the page `page(at:in:actions:)` returns
/// and redraws when what it read changes. The shell supplies the header, Back, Skip and the buttons; a step never
/// presents the wizard and never writes progress, it calls `actions`.
@MainActor protocol SetupStep: AnyObject {
    var id: SetupStepID { get }
    /// Its name: "Voice". The focused header and Done's skipped row use it.
    var title: String { get }
    /// The Settings row that opens its focused wizard: "Set up voice…".
    var settingsRowTitle: String { get }
    /// A badge on that row from live state ("not set up", "installed"), or nil.
    var settingsBadge: String? { get }
    /// False hides Skip in the header for this step.
    var canSkip: Bool { get }
    /// Whether the header shows Skip in `mode`: false where a page has a Skip link of its own, so there aren't two.
    func showsHeaderSkip(in mode: SetupMode) -> Bool
    /// How many pages it shows in `mode`; at least 1.
    func pageCount(in mode: SetupMode) -> Int
    /// Page `index` (0-based) in `mode`, wired to the shell through `actions`.
    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage
    /// Done's line once it is done: "mac-mini.local over SSH", "Dracula, 13 pt".
    func doneSummary() -> String
}

extension SetupStep {
    func showsHeaderSkip(in mode: SetupMode) -> Bool { canSkip }
}

/// A step that can be busy (saving, checking): while it is, the wizard doesn't close, go back or skip under it.
@MainActor protocol SetupStepBusy {
    var isBusy: Bool { get }
}

/// A step with work to undo when the run moves past it or the wizard closes, such as a server it began adding and
/// didn't save.
@MainActor protocol SetupStepEnding {
    /// The run moved past the step, skipped or done.
    func stepConcluded(_ outcome: SetupOutcome)
    func wizardClosed()
}

struct SetupButton {
    let title: String
    var isEnabled = true
    /// Shows a spinner in place of the title and ignores taps.
    var isBusy = false
    let action: @MainActor () -> Void
}

struct SetupPage {
    /// The page's accessibility identifier: `setup.page.<stepID>.<name>`.
    let identifier: String
    let content: AnyView
    var primary: SetupButton
    /// The link under the primary button ("Skip voice", "Not now"), or nil.
    var secondary: SetupButton?
    /// The content scrolls itself, a Form: the shell lays it full-bleed under the bar, without its own scroll view
    /// and margins. The buttons stay pinned under it either way.
    var scrollsItself = false
}

/// What a page can ask of the shell.
@MainActor struct SetupPageActions {
    /// The step's next page, or, on its last page, `finishStep()`.
    let next: () -> Void
    /// Records `.done` and moves on: the next step, Done, or the end of a focused wizard.
    let finishStep: () -> Void
    /// Records `.skipped` and moves on, as the header's Skip does.
    let skipStep: () -> Void
}

/// What a step is built with.
@MainActor struct SetupContext {
    let model: VoiceMuxRootModel
    let shortcutStore: ShortcutStore
    /// `VoiceMuxProcessEnvironment.current`, for a step's UI-test fakes.
    let environment: [String: String]
    /// Shared by the steps made from this context, one run's: what one step did that a later one reads.
    let run: SetupRunShared

    init(model: VoiceMuxRootModel, shortcutStore: ShortcutStore, environment: [String: String]) {
        self.model = model
        self.shortcutStore = shortcutStore
        self.environment = environment
        run = SetupRunShared()
    }
}

/// What a run's steps tell each other.
@Observable @MainActor final class SetupRunShared {
    /// The server step 1 connected in this run, for the steps after it to start on.
    fileprivate(set) var connectedServerID: SavedServer.ID?

    /// For the server step.
    func serverConnected(_ id: SavedServer.ID) {
        connectedServerID = id
    }
}
