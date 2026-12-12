import CoreGraphics
import Foundation

struct GhosttyKeyboardViewportTransitionCoordinator: Equatable {
    private(set) var isAwaitingSystemKeyboardPresentation = false
    /// The fallback's token is bookkeeping for the timer it schedules, which nothing on screen shows. It is kept in
    /// a box the coordinator's copies share, so issuing one doesn't change the coordinator's value: the screen keeps
    /// the coordinator in its state, where a change runs the screen's whole body again.
    private let fallbackGateBox = FallbackGateBox()

    private final class FallbackGateBox {
        var gate = GhosttyKeyboardViewportFallbackTokenGate()
    }

    private var fallbackGate: GhosttyKeyboardViewportFallbackTokenGate {
        get { fallbackGateBox.gate }
        nonmutating set { fallbackGateBox.gate = newValue }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isAwaitingSystemKeyboardPresentation == rhs.isAwaitingSystemKeyboardPresentation
            && lhs.fallbackGateBox === rhs.fallbackGateBox
    }

    mutating func transitionRequest(
        forToggle projection: GhosttyKeyboardToggleProjection
    ) -> GhosttyKeyboardViewportTransitionRequest? {
        guard let request = projection.transitionRequest else { return nil }
        isAwaitingSystemKeyboardPresentation = projection.shouldAwaitSystemKeyboardPresentation
        return request
    }

    mutating func performKeyboardToggleTransition(
        projection: GhosttyKeyboardToggleProjection,
        beginTransition: (GhosttyKeyboardViewportTransitionRequest) -> Void,
        applyKeyboardToggle: () -> GhosttyKeyboardChromeMode,
        completeTransition: () -> Void
    ) {
        if let request = transitionRequest(forToggle: projection) {
            beginTransition(request)
        }

        let resultingMode = applyKeyboardToggle()
        if projection.startsSystemKeyboardTransition,
           resultingMode != projection.expectedMode {
            completeTransition()
        }
    }

    mutating func observeKeyboardVisibility(isVisible: Bool) {
        guard isVisible else { return }
        isAwaitingSystemKeyboardPresentation = false
    }

    mutating func clearAwaitingSystemKeyboardPresentation() {
        isAwaitingSystemKeyboardPresentation = false
    }

    mutating func prepareUnexpectedHideRecovery() -> GhosttyKeyboardViewportTransitionRequest {
        isAwaitingSystemKeyboardPresentation = true
        return GhosttyKeyboardViewportTransitionRequest(
            target: .shown,
            allowsTargetOverride: true,
            fallbackDelay: GhosttyKeyboardViewportTransitionTiming.systemPresentationFallbackDelay
        )
    }

    mutating func beginTransition(
        _ request: GhosttyKeyboardViewportTransitionRequest,
        viewportCoordinator: inout GhosttyTerminalViewportCoordinator,
        liveSize: CGSize
    ) -> GhosttyKeyboardViewportTransitionBeginResult {
        let didStart = viewportCoordinator.beginKeyboardTransition(
            target: request.target,
            allowsTargetOverride: request.allowsTargetOverride,
            liveSize: liveSize
        )
        return GhosttyKeyboardViewportTransitionBeginResult(
            didStart: didStart,
            fallbackToken: fallbackGate.issueToken(),
            fallbackDelay: request.fallbackDelay
        )
    }

    mutating func completeTransition(
        viewportCoordinator: inout GhosttyTerminalViewportCoordinator,
        liveSize: CGSize
    ) -> GhosttyKeyboardViewportTransitionCompletionResult? {
        guard viewportCoordinator.isKeyboardTransitionActive else { return nil }

        fallbackGate.invalidate()
        isAwaitingSystemKeyboardPresentation = false
        let target = viewportCoordinator.keyboardTransitionTarget
        viewportCoordinator.completeKeyboardTransition(liveSize: liveSize)
        return GhosttyKeyboardViewportTransitionCompletionResult(target: target)
    }

    mutating func completeTransitionFromFallback(
        token: UInt64,
        viewportCoordinator: inout GhosttyTerminalViewportCoordinator,
        liveSize: CGSize
    ) -> GhosttyKeyboardViewportTransitionCompletionResult? {
        guard fallbackGate.accepts(token) else { return nil }
        guard viewportCoordinator.isKeyboardTransitionActive else { return nil }
        return completeTransition(
            viewportCoordinator: &viewportCoordinator,
            liveSize: liveSize
        )
    }
}

struct GhosttyKeyboardViewportFallbackTokenGate: Equatable {
    private var currentToken: UInt64 = 0

    mutating func issueToken() -> UInt64 {
        currentToken += 1
        return currentToken
    }

    mutating func invalidate() {
        currentToken += 1
    }

    func accepts(_ token: UInt64) -> Bool {
        currentToken == token
    }
}
