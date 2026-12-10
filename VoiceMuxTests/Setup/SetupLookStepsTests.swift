@testable import VoiceMux
import XCTest

/// The polish lane's setup steps: their names, pages and buttons.
@MainActor
final class SetupLookStepsTests: XCTestCase {
    private func makeContext() -> SetupContext {
        SetupContext(
            model: makeRootModelFixture(servers: []).model,
            shortcutStore: ShortcutStore(repository: NoShortcutsRepository()),
            environment: [:]
        )
    }

    private let actions = SetupPageActions(next: {}, finishStep: {}, skipStep: {})

    private func pages(_ step: any SetupStep, _ mode: SetupMode) -> [SetupPage] {
        (0..<step.pageCount(in: mode)).map { step.page(at: $0, in: mode, actions: actions) }
    }

    func testStepsHaveTheirCatalogTitlesAndRows() {
        let context = makeContext()
        let appearance = AppearanceSetupStep(context: context)
        XCTAssertEqual(appearance.id, .appearance)
        XCTAssertEqual(appearance.title, "Look")
        XCTAssertEqual(appearance.settingsRowTitle, "Tune the look…")
        let terminal = TerminalLookSetupStep(context: context)
        XCTAssertEqual(terminal.id, .terminal)
        XCTAssertEqual(terminal.title, "Terminal")
        XCTAssertEqual(terminal.settingsRowTitle, "Tune the look…")
        for step in [appearance, terminal] as [any SetupStep] {
            XCTAssertNil(step.settingsBadge)
            XCTAssertTrue(step.canSkip)
        }
    }

    func testPageCounts() {
        let context = makeContext()
        XCTAssertEqual(AppearanceSetupStep(context: context).pageCount(in: .full), 1)
        XCTAssertEqual(AppearanceSetupStep(context: context).pageCount(in: .focused), 1)
        XCTAssertEqual(TerminalLookSetupStep(context: context).pageCount(in: .full), 1)
        XCTAssertEqual(TerminalLookSetupStep(context: context).pageCount(in: .focused), 3)
    }

    func testMakeItYoursPage() {
        let page = pages(AppearanceSetupStep(context: makeContext()), .full)[0]
        XCTAssertEqual(page.identifier, "setup.page.appearance.look")
        XCTAssertTrue(page.scrollsItself, "Make it yours is a Form")
        XCTAssertEqual(page.primary.title, "Next")
        XCTAssertNil(page.secondary)
    }

    func testFocusedTerminalPagesAndButtons() {
        let focused = pages(TerminalLookSetupStep(context: makeContext()), .focused)
        XCTAssertEqual(
            focused.map(\.identifier),
            ["setup.page.terminal.theme", "setup.page.terminal.text", "setup.page.terminal.screen"]
        )
        XCTAssertEqual(focused.map(\.primary.title), ["Next", "Next", "Done"])
        XCTAssertTrue(focused.allSatisfy { $0.secondary == nil })
        XCTAssertTrue(focused.allSatisfy(\.scrollsItself), "the Terminal pages are Forms")
        let full = pages(TerminalLookSetupStep(context: makeContext()), .full)
        XCTAssertEqual(full.map(\.identifier), ["setup.page.terminal.theme"])
        XCTAssertEqual(full.map(\.primary.title), ["Next"])
    }

    func testPrimariesCallNextThenFinish() {
        var calls: [String] = []
        let recording = SetupPageActions(
            next: { calls.append("next") }, finishStep: { calls.append("finish") }, skipStep: { calls.append("skip") }
        )
        let terminal = TerminalLookSetupStep(context: makeContext())
        for index in 0..<3 {
            terminal.page(at: index, in: .focused, actions: recording).primary.action()
        }
        AppearanceSetupStep(context: makeContext()).page(at: 0, in: .full, actions: recording).primary.action()
        XCTAssertEqual(calls, ["next", "next", "finish", "finish"])
    }

    func testDoneSummaryIsTheLook() {
        let context = makeContext()
        let expected = SetupLookRules.lookSummary(context.model.setupShownSettings)
        XCTAssertEqual(AppearanceSetupStep(context: context).doneSummary(), expected)
        XCTAssertEqual(TerminalLookSetupStep(context: context).doneSummary(), expected)
    }

    func testCatalogMakesThePolishSteps() {
        let context = makeContext()
        XCTAssertTrue(SetupStepCatalog.makeStep(.appearance, context: context) is AppearanceSetupStep)
        XCTAssertTrue(SetupStepCatalog.makeStep(.terminal, context: context) is TerminalLookSetupStep)
    }

    func testKeyboardStepTitlesPagesAndButtons() {
        let step = KeyboardSetupStep(context: makeContext())
        XCTAssertEqual(step.id, .keyboard)
        XCTAssertEqual(step.title, "Keyboard & Toolbar")
        XCTAssertEqual(step.settingsRowTitle, "Choose your keys…")
        XCTAssertNil(step.settingsBadge)
        XCTAssertEqual(step.pageCount(in: .full), 1)
        let focused = pages(step, .focused)
        XCTAssertEqual(
            focused.map(\.identifier),
            ["setup.page.keyboard.keys", "setup.page.keyboard.composer", "setup.page.keyboard.menus"]
        )
        XCTAssertEqual(focused.map(\.primary.title), ["Next", "Next", "Done"])
        XCTAssertTrue(focused.allSatisfy(\.scrollsItself), "the Keyboard & Toolbar pages are Forms")
        XCTAssertEqual(step.doneSummary(), TerminalToolbarKeys.default.compactSummary)
    }

    func testKeyPagesSayWhenTmuxSetsTheToolbar() {
        let writer = FakeSetupSettingsWriter()
        XCTAssertEqual(KeyboardSetupStep.notes(for: writer), [])
        writer.setupTmuxSetsToolbar = true
        XCTAssertEqual(
            KeyboardSetupStep.notes(for: writer),
            ["This server's tmux config sets its own toolbar; these keys are for other servers."]
        )
    }

    func testTheKeysPreviewOpensHistoryOnlyWithAHistKey() {
        XCTAssertEqual(KeyboardSetupStep.keysPreviewParts(TerminalToolbarKeys([.escape, .history])), [.toolbar, .menu])
        XCTAssertEqual(KeyboardSetupStep.keysPreviewParts(TerminalToolbarKeys([.escape])), [.toolbar])
    }

    func testTheMenusPickerOffersHistoryThenTwoOfTheServersMenus() {
        func menu(_ name: String) -> TmuxMenu { TmuxMenu(name: name, label: name, symbol: nil, entries: []) }
        let offered = KeyboardSetupStep.previewMenus(["git": menu("git"), "build": menu("build"), "ai": menu("ai")])
        XCTAssertEqual(offered.map(\.title), ["History", "ai", "build"])
        XCTAssertEqual(KeyboardSetupStep.previewMenus([:]).map(\.title), ["History"])
    }

    func testCatalogMakesTheKeyboardStep() {
        XCTAssertTrue(SetupStepCatalog.makeStep(.keyboard, context: makeContext()) is KeyboardSetupStep)
    }

    func testTourHasFiveCardsInOrderWithTheirCopy() {
        XCTAssertEqual(TourCard.allCases.map(\.name), ["composer", "voice", "previews", "history", "agent dots"])
        XCTAssertEqual(TourCard.allCases.map(\.title), ["The composer", "Voice", "Previews", "History", "Agent dots"])
        XCTAssertEqual(
            TourCard.composer.body,
            "Write with the full iOS keyboard, spelling and dictation, then send to the pane. Empty sends Enter."
        )
        XCTAssertEqual(
            TourCard.agentDots.body,
            "Each window in the menu shows a dot per agent: working, idle, or needing you."
        )
    }

    func testTourStepTitleAndPage() {
        let step = TourSetupStep(context: makeContext())
        XCTAssertEqual(step.id, .tour)
        XCTAssertEqual(step.title, "Tour")
        XCTAssertTrue(step.canSkip)
        XCTAssertNil(step.settingsBadge)
        XCTAssertEqual(step.pageCount(in: .full), 1)
        XCTAssertEqual(step.pageCount(in: .focused), 1)
        let page = pages(step, .full)[0]
        XCTAssertEqual(page.identifier, "setup.page.tour.cards")
        XCTAssertEqual(page.primary.title, "Next")
        XCTAssertEqual(step.doneSummary(), "Tour")
    }

    func testTheAgentDotsCardCyclesTheFirstAgent() {
        XCTAssertEqual(TourCard.nextAgentState(.working), .idle)
        XCTAssertEqual(TourCard.nextAgentState(.idle), .needsAttention)
        XCTAssertEqual(TourCard.nextAgentState(.needsAttention), .working)
    }

    func testCatalogMakesTheTourStep() {
        XCTAssertTrue(SetupStepCatalog.makeStep(.tour, context: makeContext()) is TourSetupStep)
    }
}

private actor NoShortcutsRepository: ShortcutRepository {
    func loadSnapshot() async throws -> ShortcutStoreSnapshot { ShortcutStoreSnapshot() }
    func saveSnapshot(_ snapshot: ShortcutStoreSnapshot) async throws {}
}
