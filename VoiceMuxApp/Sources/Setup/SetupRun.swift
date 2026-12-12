import Foundation
import Observation

/// One time through a wizard: the full one (on first launch, or again from Settings) or a group's focused one.
/// It decides where the wizard is, what the header says and where each button goes, and keeps each step's outcome.
@Observable @MainActor final class SetupRun: Identifiable {
    enum Kind: Equatable {
        case firstLaunch
        case again
        case focused(SetupFocus)
    }

    enum Position: Equatable {
        case welcome
        case step(index: Int, page: Int)
        case done
    }

    /// What sits at the header's leading edge.
    enum LeadingControl: Equatable {
        case none, back, close
    }

    let id = UUID()
    let kind: Kind
    let steps: [any SetupStep]
    private(set) var position: Position
    /// This run's outcomes; each is also kept in the progress store.
    private(set) var outcomes: [SetupStepID: SetupOutcome] = [:]
    private(set) var isClosed = false

    @ObservationIgnored private let progress: SetupProgressStore

    /// A first launch without `startingAt` begins at Welcome; anything else at `startingAt`, or the first step.
    init(kind: Kind, steps: [any SetupStep], progress: SetupProgressStore, startingAt: SetupStepID? = nil) {
        self.kind = kind
        self.steps = steps
        self.progress = progress
        if kind == .firstLaunch, startingAt == nil {
            position = .welcome
        } else {
            position = .step(index: startingAt.flatMap { id in steps.firstIndex { $0.id == id } } ?? 0, page: 0)
        }
        if kind == .firstLaunch { progress.isFirstRunStarted = true }
        VoiceMuxLog.info(.ui, "setup.shown", ["kind": Self.label(kind), "at": positionLabel])
    }

    private var isFocused: Bool {
        if case .focused = kind { true } else { false }
    }

    private var mode: SetupMode { isFocused ? .focused : .full }

    /// The full wizard numbers its steps and then Done: 6 with five steps.
    private var fullTotal: Int { steps.count + 1 }

    /// The bar's title: "Setup", or a focused wizard's step name; nil on Welcome, which has no bar.
    var navigationTitle: String? {
        guard numbered != nil else { return nil }
        return isFocused ? steps.first?.title ?? "Setup" : "Setup"
    }

    /// "2 of 6": what the bar's dots show, for VoiceOver; nil on Welcome.
    var stepCount: String? {
        numbered.map { "\($0.filled) of \($0.total)" }
    }

    /// The bar's dots: one per numbered position, the current one lit; nil on Welcome.
    var progressDots: (count: Int, current: Int)? {
        numbered.map { ($0.total, $0.filled - 1) }
    }

    /// "Setup · 2 of 6", "Voice · 2 of 3": the title and the count together; nil on Welcome.
    var headerTitle: String? {
        guard let navigationTitle, let stepCount else { return nil }
        return "\(navigationTitle) · \(stepCount)"
    }

    private var numbered: (filled: Int, total: Int)? {
        switch position {
        case .welcome:
            nil
        case .step(let index, let page):
            isFocused ? (page + 1, pageCount(of: index)) : (index + 1, fullTotal)
        case .done:
            (fullTotal, fullTotal)
        }
    }

    var showsSkip: Bool {
        guard case .step(let index, _) = position else { return false }
        return steps[index].showsHeaderSkip(in: mode)
    }

    var leadingControl: LeadingControl {
        switch position {
        case .welcome, .done:
            return .none
        case .step(let index, let page):
            if index > 0 || page > 0 { return .back }
            return kind == .firstLaunch ? .back : .close
        }
    }

    /// A step's outcome in this run, or else from an earlier one, as Done lists it.
    func outcome(for id: SetupStepID) -> SetupOutcome? {
        outcomes[id] ?? progress.outcome(id)
    }

    /// The step on screen is working; Back, Skip and Close wait for it.
    var isBusy: Bool {
        (currentStep as? SetupStepBusy)?.isBusy ?? false
    }

    /// The step on screen, if a step is.
    var currentStep: (any SetupStep)? {
        guard case .step(let index, _) = position else { return nil }
        return steps[index]
    }

    var currentMode: SetupMode { mode }

    /// From Welcome to the first step.
    func start() {
        guard position == .welcome else { return }
        move(to: .step(index: 0, page: 0))
    }

    func next() {
        guard case .step(let index, let page) = position else { return }
        if page + 1 < pageCount(of: index) {
            move(to: .step(index: index, page: page + 1))
        } else {
            finishStep()
        }
    }

    func back() {
        guard !isBusy, case .step(let index, let page) = position else { return }
        if page > 0 {
            move(to: .step(index: index, page: page - 1))
        } else if index > 0 {
            move(to: .step(index: index - 1, page: pageCount(of: index - 1) - 1))
        } else if kind == .firstLaunch {
            move(to: .welcome)
        }
    }

    func finishStep() {
        conclude(.done)
    }

    func skipStep() {
        guard !isBusy else { return }
        conclude(.skipped)
    }

    /// "I'll set it up myself": the first run is over and the wizard goes.
    func setUpMyself() {
        progress.isFirstRunFinished = true
        close()
    }

    func close() {
        guard !isClosed, !isBusy else { return }
        isClosed = true
        for step in steps {
            (step as? SetupStepEnding)?.wizardClosed()
        }
        VoiceMuxLog.info(.ui, "setup.closed", ["kind": Self.label(kind), "at": positionLabel])
    }

    func actions() -> SetupPageActions {
        SetupPageActions(
            next: { [weak self] in self?.next() },
            finishStep: { [weak self] in self?.finishStep() },
            skipStep: { [weak self] in self?.skipStep() }
        )
    }

    private func conclude(_ outcome: SetupOutcome) {
        guard case .step(let index, _) = position else { return }
        let id = steps[index].id
        outcomes[id] = outcome
        progress.record(outcome, for: id)
        (steps[index] as? SetupStepEnding)?.stepConcluded(outcome)
        VoiceMuxLog.info(.settings, "setup.step", ["step": id.rawValue, "outcome": outcome.rawValue])
        // A first run carried on from an earlier launch passes steps that already have an outcome.
        let next = steps.indices.dropFirst(index + 1).first { later in
            kind != .firstLaunch || progress.outcome(steps[later].id) == nil
        }
        if isFocused {
            close()
        } else if let next {
            move(to: .step(index: next, page: 0))
        } else {
            progress.isFirstRunFinished = true
            move(to: .done)
        }
    }

    private func move(to position: Position) {
        self.position = position
    }

    private func pageCount(of index: Int) -> Int {
        max(1, steps[index].pageCount(in: mode))
    }

    private var positionLabel: String {
        switch position {
        case .welcome: "welcome"
        case .step(let index, let page): "\(steps[index].id.rawValue).\(page)"
        case .done: "done"
        }
    }

    private static func label(_ kind: Kind) -> String {
        switch kind {
        case .firstLaunch: "firstLaunch"
        case .again: "again"
        case .focused(let focus): "focused.\(focus.rawValue)"
        }
    }
}
