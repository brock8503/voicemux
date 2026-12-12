import SwiftUI
@testable import VoiceMux
import XCTest

/// A step with `pages` pages in either mode, for driving a run.
@MainActor final class FakeSetupStep: SetupStep {
    let id: SetupStepID
    let title: String
    let pages: Int
    let canSkip: Bool
    /// Its full-mode pages have a Skip link of their own, like Voice's checklist.
    var hasOwnSkipInFull = false
    var settingsRowTitle: String { "Set up \(title)…" }
    var settingsBadge: String? { nil }

    init(_ id: SetupStepID, title: String? = nil, pages: Int = 1, canSkip: Bool = true) {
        self.id = id
        self.title = title ?? id.rawValue
        self.pages = pages
        self.canSkip = canSkip
    }

    func pageCount(in mode: SetupMode) -> Int { pages }

    func showsHeaderSkip(in mode: SetupMode) -> Bool { canSkip && !(hasOwnSkipInFull && mode == .full) }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(identifier: "p", content: AnyView(EmptyView()), primary: SetupButton(title: "Next") {})
    }

    func doneSummary() -> String { title }
}

@MainActor final class BusyFakeSetupStep: SetupStep, SetupStepBusy {
    let id: SetupStepID
    let pages: Int
    var isBusy = false
    let title = "Busy"
    let settingsRowTitle = "Set up…"
    var settingsBadge: String? { nil }
    let canSkip = true

    init(_ id: SetupStepID, pages: Int) {
        self.id = id
        self.pages = pages
    }

    func pageCount(in mode: SetupMode) -> Int { pages }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(identifier: "p", content: AnyView(EmptyView()), primary: SetupButton(title: "Next") {})
    }

    func doneSummary() -> String { title }
}

@MainActor final class EndingFakeSetupStep: SetupStep, SetupStepEnding {
    let id: SetupStepID
    private(set) var concluded: [SetupOutcome] = []
    let title = "Ending"
    let settingsRowTitle = "Set up…"
    var settingsBadge: String? { nil }
    let canSkip = true

    init(_ id: SetupStepID) { self.id = id }

    func pageCount(in mode: SetupMode) -> Int { 1 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(identifier: "p", content: AnyView(EmptyView()), primary: SetupButton(title: "Next") {})
    }

    func doneSummary() -> String { title }
    func stepConcluded(_ outcome: SetupOutcome) { concluded.append(outcome) }
    func wizardClosed() {}
}

@MainActor
final class SetupRunTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: SetupProgressStore!

    override func setUp() async throws {
        try await super.setUp()
        defaults = UserDefaults(suiteName: "SetupRunTests")
        defaults.removePersistentDomain(forName: "SetupRunTests")
        store = SetupProgressStore(defaults: defaults)
    }

    private func fullSteps(pages: [Int] = [1, 1, 1, 1, 1]) -> [any SetupStep] {
        zip(SetupStepID.fullOrder, pages).map { FakeSetupStep($0, pages: $1) }
    }

    func testFullRunHeaderCountsStepsOfSix() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store)
        run.start()
        XCTAssertEqual(run.headerTitle, "Setup · 1 of 6")
        XCTAssertEqual(run.navigationTitle, "Setup")
        XCTAssertEqual(run.stepCount, "1 of 6")
        XCTAssertEqual(run.progressDots?.count, 6)
        XCTAssertEqual(run.progressDots?.current, 0)

        for _ in 0..<4 { run.finishStep() }
        XCTAssertEqual(run.headerTitle, "Setup · 5 of 6")

        run.finishStep()
        XCTAssertEqual(run.position, .done)
        XCTAssertEqual(run.headerTitle, "Setup · 6 of 6")
        XCTAssertEqual(run.stepCount, "6 of 6")
        XCTAssertEqual(run.progressDots?.current, 5)
    }

    func testWelcomeHasNoHeaderOrSkip() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store)
        XCTAssertEqual(run.position, .welcome)
        XCTAssertNil(run.headerTitle)
        XCTAssertNil(run.navigationTitle, "Welcome shows a bar")
        XCTAssertFalse(run.showsSkip)
        XCTAssertEqual(run.leadingControl, .none)
    }

    func testSkipRecordsSkippedAndJumpsToTheNextStep() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(pages: [3, 1, 1, 1, 1]), progress: store)
        run.start()
        run.next()
        XCTAssertEqual(run.position, .step(index: 0, page: 1))
        XCTAssertTrue(run.showsSkip)

        run.skipStep()
        XCTAssertEqual(run.outcomes[.server], .skipped)
        XCTAssertEqual(run.position, .step(index: 1, page: 0))
        XCTAssertEqual(store.outcome(.server), .skipped)
    }

    func testAPageWithItsOwnSkipHidesTheHeadersInThatModeOnly() {
        let voice = FakeSetupStep(.voice)
        voice.hasOwnSkipInFull = true
        let full = SetupRun(kind: .firstLaunch, steps: [voice], progress: store)
        full.start()
        XCTAssertFalse(full.showsSkip, "two Skips on the checklist")
        let focused = SetupRun(kind: .focused(.voice), steps: [voice], progress: store)
        focused.start()
        XCTAssertTrue(focused.showsSkip)
    }

    func testAStepThatCantBeSkippedHidesSkip() {
        let run = SetupRun(kind: .again, steps: [FakeSetupStep(.server, canSkip: false)], progress: store)
        XCTAssertFalse(run.showsSkip)
    }

    func testBackCrossesStepsAndStopsAtTheStart() {
        let first = SetupRun(kind: .firstLaunch, steps: fullSteps(pages: [2, 1, 1, 1, 1]), progress: store)
        first.start()
        XCTAssertEqual(first.leadingControl, .back)
        first.next()
        first.next()
        XCTAssertEqual(first.position, .step(index: 1, page: 0))
        first.back()
        XCTAssertEqual(first.position, .step(index: 0, page: 1))
        first.back()
        XCTAssertEqual(first.position, .step(index: 0, page: 0))
        first.back()
        XCTAssertEqual(first.position, .welcome)

        let again = SetupRun(kind: .again, steps: fullSteps(), progress: store, startingAt: .server)
        XCTAssertEqual(again.position, .step(index: 0, page: 0))
        XCTAssertEqual(again.leadingControl, .close)
        again.finishStep()
        XCTAssertEqual(again.leadingControl, .back)
    }

    func testFocusedRunShowsTheStepsOwnCountAndClosesAfterItsLastPage() {
        let run = SetupRun(
            kind: .focused(.voice), steps: [FakeSetupStep(.voice, title: "Voice", pages: 3)], progress: store
        )
        XCTAssertEqual(run.headerTitle, "Voice · 1 of 3")
        XCTAssertEqual(run.navigationTitle, "Voice")
        XCTAssertEqual(run.stepCount, "1 of 3")
        XCTAssertEqual(run.progressDots?.count, 3)
        XCTAssertEqual(run.leadingControl, .close)
        run.next()
        XCTAssertEqual(run.headerTitle, "Voice · 2 of 3")
        XCTAssertEqual(run.leadingControl, .back)
        run.next()
        run.next()
        XCTAssertTrue(run.isClosed)
        XCTAssertEqual(run.outcomes[.voice], .done)
        XCTAssertNotEqual(run.position, .done)
    }

    func testSetUpMyselfFinishesTheFirstRunAndCloses() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store)
        run.setUpMyself()
        XCTAssertTrue(run.isClosed)
        XCTAssertTrue(store.isFirstRunFinished)
    }

    func testReachingDoneFinishesTheFirstRun() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store)
        run.start()
        for _ in 0..<4 { run.finishStep() }
        XCTAssertFalse(store.isFirstRunFinished)
        run.skipStep()
        XCTAssertEqual(run.position, .done)
        XCTAssertTrue(store.isFirstRunFinished)
        XCTAssertEqual(run.outcomes[.tmuxPlugin], .skipped)
        XCTAssertFalse(run.isClosed)
        run.close()
        XCTAssertTrue(run.isClosed)
    }

    func testAFullRunCanStartPartWay() {
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store, startingAt: .tour)
        XCTAssertEqual(run.position, .step(index: 2, page: 0))
        XCTAssertEqual(run.headerTitle, "Setup · 3 of 6")
    }

    func testAFirstRunMarksItselfStarted() {
        XCTAssertFalse(store.isFirstRunStarted)
        _ = SetupRun(kind: .again, steps: fullSteps(), progress: store, startingAt: .server)
        XCTAssertFalse(store.isFirstRunStarted)
        _ = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store)
        XCTAssertTrue(store.isFirstRunStarted)
    }

    /// A resumed first run doesn't stop at a step that already has an outcome, from a focused run in between.
    func testAResumedFirstRunPassesStepsAlreadyConcluded() {
        store.record(.done, for: .voice)
        let run = SetupRun(kind: .firstLaunch, steps: fullSteps(), progress: store, startingAt: .server)
        run.finishStep()
        XCTAssertEqual(run.position, .step(index: 2, page: 0))
    }

    /// While a step works (saving a server, say), the wizard can't close or move on under it.
    func testABusyStepKeepsTheWizardFromClosingOrMovingOn() {
        let busy = BusyFakeSetupStep(.server, pages: 2)
        let run = SetupRun(kind: .again, steps: [busy] + Array(fullSteps().dropFirst()), progress: store, startingAt: .server)
        run.next()
        busy.isBusy = true
        XCTAssertTrue(run.isBusy)
        run.skipStep()
        run.back()
        run.close()
        XCTAssertEqual(run.position, .step(index: 0, page: 1))
        XCTAssertFalse(run.isClosed)
        busy.isBusy = false
        run.close()
        XCTAssertTrue(run.isClosed)
    }

    /// A step hears as soon as the run moves past it, skipped or finished, not only when the wizard closes.
    func testAConcludedStepHearsItAtOnce() {
        let first = EndingFakeSetupStep(.server)
        let second = EndingFakeSetupStep(.voice)
        let run = SetupRun(kind: .again, steps: [first, second], progress: store, startingAt: .server)
        run.skipStep()
        XCTAssertEqual(first.concluded, [.skipped])
        XCTAssertEqual(second.concluded, [])
        run.finishStep()
        XCTAssertEqual(second.concluded, [.done])
    }

    func testPageActionsDriveTheRun() {
        let run = SetupRun(kind: .again, steps: fullSteps(pages: [2, 1, 1, 1, 1]), progress: store, startingAt: .server)
        let actions = run.actions()
        actions.next()
        XCTAssertEqual(run.position, .step(index: 0, page: 1))
        actions.next()
        XCTAssertEqual(run.position, .step(index: 1, page: 0))
        XCTAssertEqual(run.outcomes[.server], .done)
        actions.skipStep()
        XCTAssertEqual(run.outcomes[.voice], .skipped)
        actions.finishStep()
        XCTAssertEqual(run.outcomes[.tour], .done)
    }
}
