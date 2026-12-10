import CoreGraphics
import Foundation
import Observation
import QuartzCore
import UIKit

/// Turns a held thumb's travel into arrow keys by following it. Travel is measured along one axis from where the
/// current run began: the hold, or the last place the thumb turned back. One arrow goes per step of travel, up to
/// `Metrics.arrowsPerRun`; travelling further or holding still sends nothing more, so the count is always the
/// distance and nothing repeats. The hold's first arrow takes `Metrics.firstArrowSteps`, a step and a half, so a hold
/// that only shifts a little sends nothing; the arrows after it come a step apart. Turning back starts a new run from
/// the turn, whose first arrow takes a whole step more: a thumb resting by a step's edge, wobbling less than a step,
/// sends nothing either way. Points are in window coordinates.
struct GhosttyKeyboardCursorTrackpad {
    enum Direction: Equatable, CaseIterable {
        case left
        case right
        case up
        case down
    }

    enum Metrics {
        /// Thumb travel per arrow, the same every way: two rows going up or down. One row and one column (16 and
        /// 7.8) made a single arrow too hard to send on its own, and two columns (15.6) made sideways steps feel
        /// shorter than vertical ones.
        static let rowTravel: CGFloat = 32
        static let columnTravel: CGFloat = 32
        /// Steps of travel the hold's first arrow takes: 48 points. Two (64) was too long a drag. Turns, switches of
        /// axis and re-grips step once.
        static let firstArrowSteps: CGFloat = 1.5
        /// The most arrows one run sends: four rows or four columns.
        static let arrowsPerRun = 4
        /// Travel from the hold before the axis is chosen.
        static let axisLock: CGFloat = 6
        /// Travel from a run's start before it has a direction.
        static let runStart: CGFloat = 4
        /// Coming back this far from a run's furthest point turns it around. Well under a step, so a turn alone
        /// never sends an arrow back.
        static let turnBack: CGFloat = 8
        /// The recent path that decides a switch of axis, and how much of it the other axis must make up.
        static let axisSwitchPath: CGFloat = 28
        static let axisSwitchTravel: CGFloat = 14
    }

    /// What one move of the thumb sends.
    struct Step: Equatable {
        var direction: Direction?
        var arrows = 0
    }

    private struct Run {
        /// Where the run began, along the axis, relative to the hold.
        var anchor: CGFloat = 0
        /// +1 toward down or right, -1 toward up or left, 0 before the run has a direction.
        var sign: CGFloat = 0
        /// The furthest the run has gone.
        var peak: CGFloat = 0
        /// Arrows the run has sent.
        var sent = 0
        /// Steps of travel the run takes before its first arrow, beyond the one every arrow takes; a fraction for the
        /// hold's first arrow.
        var lead: CGFloat = 0
    }

    private let origin: CGPoint
    private var last: CGPoint
    private var isVertical: Bool?
    private var recentPath: [CGVector] = []
    private var run: Run
    /// Whether the next arrow is the hold's first, and so takes the hold's longer travel.
    private var awaitsFirstArrow: Bool
    /// The way the arrows are going.
    private(set) var direction: Direction?
    /// 0 to 1, in steps of a quarter: how many of the run's arrows have gone.
    var progress: CGFloat { CGFloat(run.sent) / CGFloat(Metrics.arrowsPerRun) }

    /// `afterHold` is false for a re-grip, which carries on a drag whose first arrow has gone.
    init(at point: CGPoint, afterHold: Bool = true) {
        origin = point
        last = point
        awaitsFirstArrow = afterHold
        run = Run(lead: afterHold ? Metrics.firstArrowSteps - 1 : 0)
    }

    /// A run that starts at `anchor`: until an arrow has gone it still takes the hold's longer travel.
    private func newRun(anchor: CGFloat, sign: CGFloat = 0, peak: CGFloat) -> Run {
        Run(anchor: anchor, sign: sign, peak: peak, lead: awaitsFirstArrow ? Metrics.firstArrowSteps - 1 : 0)
    }

    /// The thumb has moved far enough to choose an axis.
    var hasMoved: Bool { isVertical != nil }

    mutating func move(to point: CGPoint) -> Step {
        let delta = CGVector(dx: point.x - last.x, dy: point.y - last.y)
        guard delta.dx != 0 || delta.dy != 0 else { return Step() }
        last = point
        rememberPath(delta)
        return followRun(to: point)
    }

    private mutating func rememberPath(_ delta: CGVector) {
        recentPath.append(delta)
        var length: CGFloat = 0
        for index in recentPath.indices.reversed() {
            length += hypot(recentPath[index].dx, recentPath[index].dy)
            if length > Metrics.axisSwitchPath {
                recentPath.removeFirst(index)
                break
            }
        }
    }

    private mutating func followRun(to point: CGPoint) -> Step {
        if let isVertical {
            // A clear turn onto the other axis switches it. The new run starts where the turn began, so the travel
            // that showed it sends its arrows too, however finely it was reported.
            let sideways = recentPath.reduce(0) { $0 + abs($1.dx) }
            let upright = recentPath.reduce(0) { $0 + abs($1.dy) }
            if isVertical, sideways > 2 * upright, sideways >= Metrics.axisSwitchTravel {
                self.isVertical = false
                let turn = point.x - origin.x - recentPath.reduce(0) { $0 + $1.dx }
                run = newRun(anchor: turn, peak: turn)
            } else if !isVertical, upright > 2 * sideways, upright >= Metrics.axisSwitchTravel {
                self.isVertical = true
                let turn = point.y - origin.y - recentPath.reduce(0) { $0 + $1.dy }
                run = newRun(anchor: turn, peak: turn)
            }
        } else {
            let travel = CGVector(dx: point.x - origin.x, dy: point.y - origin.y)
            guard hypot(travel.dx, travel.dy) >= Metrics.axisLock else { return Step() }
            isVertical = abs(travel.dy) >= abs(travel.dx)
        }
        guard let isVertical else { return Step() }

        let position = isVertical ? point.y - origin.y : point.x - origin.x
        let travelPerArrow = isVertical ? Metrics.rowTravel : Metrics.columnTravel
        let forward: Direction = isVertical ? .down : .right
        let backward: Direction = isVertical ? .up : .left

        if run.sign == 0 {
            let travel = position - run.anchor
            guard abs(travel) >= Metrics.runStart else { return Step() }
            run.sign = travel > 0 ? 1 : -1
            run.peak = position
        }

        let retreat = (position - run.peak) * run.sign
        if retreat < -Metrics.turnBack {
            // Turned back: a new run, stepping precisely from the turn.
            run = newRun(anchor: run.peak, sign: -run.sign, peak: position)
        } else if retreat > 0 {
            run.peak = position
        }

        let heading = run.sign > 0 ? forward : backward
        let travel = max(0, (position - run.anchor) * run.sign)
        direction = heading
        let steps = (travel / travelPerArrow - run.lead).rounded(.down)
        let target = min(Metrics.arrowsPerRun, max(0, Int(steps)))
        let arrows = max(0, target - run.sent)
        run.sent += arrows
        if arrows > 0 { awaitsFirstArrow = false }
        return Step(direction: heading, arrows: arrows)
    }
}

extension GhosttyKeyboardCursorTrackpad {
    /// What the stick shows. Hidden when `anchor` is nil.
    struct FeedbackState: Equatable {
        enum Anchor: Equatable {
            /// A hold on the terminal, where the thumb was, in window coordinates.
            case thumb(CGPoint)
            /// A hold on the space bar, which reports no thumb position.
            case keyboard
        }

        var anchor: Anchor?
        var direction: Direction?
        /// 0 to 1, a quarter per arrow of the run.
        var progress: CGFloat = 0
        /// Counts the arrows sent since the hold, so each one can be shown as it goes.
        var arrowsSent = 0
        /// Set after a drag is let go: the stick fades out over this long, the re-grip window.
        var fadeOut: TimeInterval?

        var isVisible: Bool { anchor != nil }

        static let hidden = FeedbackState()
    }
}

/// The stick's state, observed only by the stick, so a drag redraws the stick and nothing else.
@MainActor
@Observable
final class GhosttyKeyboardCursorTrackpadFeedback {
    fileprivate(set) var state = GhosttyKeyboardCursorTrackpad.FeedbackState.hidden
}

/// Owns the one arrow-key gesture: its sending, haptics, the re-grip window after a terminal drag, and the stick's
/// state. Nothing repeats: every arrow comes from the thumb's travel.
@MainActor
final class GhosttyKeyboardCursorTrackpadDriver {
    enum Source: Equatable {
        case terminal
        case spaceBar
    }

    enum Ending: Equatable {
        /// The gesture sent arrows, or tried to.
        case steered
        /// Nothing was sent: a terminal hold left in place goes on to select, as before.
        case stationary
        /// A touch inside the re-grip window lifted without moving: it ends the window and does nothing else.
        case endedRegrip
    }

    enum HapticCue: Equatable {
        case holdStarted
        case arrowSent
    }

    /// After a terminal drag that sent arrows is let go, a new touch within this long carries on without the hold.
    /// Half a second keeps quick back-to-back swipes going; at a second, a swipe after slowly letting up sent more.
    static let regripWindow: TimeInterval = 0.5
    private static let arrowHapticSpacing: TimeInterval = 0.03

    let feedback = GhosttyKeyboardCursorTrackpadFeedback()

    private let playHaptic: (HapticCue) -> Void
    private weak var owner: AnyObject?
    private var source = Source.terminal
    private var sendKeyEvent: ((GhosttySurfaceKeyEvent) -> Bool)?
    /// Where the stick sits, from the hold until the gesture and its re-grip window end.
    private var anchor: FeedbackState.Anchor?
    /// Present while a touch is down.
    private var trackpad: GhosttyKeyboardCursorTrackpad?
    private var arrowsSent = 0
    private var didSteer = false
    /// The touch down is a re-grip: lifted before it moves, it is a tap that ends the window.
    private var isRegripTouch = false
    private var regripDeadline: Task<Void, Never>?
    private var regripUntil: TimeInterval?
    private var lastArrowHapticAt: TimeInterval = -.infinity

    init(
        playHaptic: @escaping (HapticCue) -> Void = { cue in
            switch cue {
            case .holdStarted: Haptic.tap(.soft)
            case .arrowSent: Haptic.selection()
            }
        }
    ) {
        self.playHaptic = playHaptic
    }

    /// Starts a gesture at `point`, in window coordinates.
    func begin(
        owner: AnyObject,
        at point: CGPoint,
        source: Source,
        sendKeyEvent: @escaping (GhosttySurfaceKeyEvent) -> Bool
    ) {
        cancelCurrentGesture()
        self.owner = owner
        self.source = source
        self.sendKeyEvent = sendKeyEvent
        anchor = source == .terminal ? .thumb(point) : .keyboard
        trackpad = GhosttyKeyboardCursorTrackpad(at: point)
        publish()
        playHaptic(.holdStarted)
    }

    /// Whether a touch now, on `owner`, carries on the drag just let go.
    func canRegrip(owner: AnyObject, at now: TimeInterval = CACurrentMediaTime()) -> Bool {
        self.owner === owner && trackpad == nil && regripUntil.map { now < $0 } == true
    }

    /// Carries on the drag from a touch inside the re-grip window: the stick stays where it is, and the arrows go
    /// to the same terminal.
    func regrip(owner: AnyObject, at point: CGPoint, now: TimeInterval = CACurrentMediaTime()) {
        guard canRegrip(owner: owner, at: now) else { return }
        regripDeadline?.cancel()
        regripDeadline = nil
        regripUntil = nil
        isRegripTouch = true
        trackpad = GhosttyKeyboardCursorTrackpad(at: point, afterHold: false)
        publish()
    }

    func update(owner: AnyObject, at point: CGPoint, now: TimeInterval = CACurrentMediaTime()) {
        guard self.owner === owner, var trackpad else { return }
        let step = trackpad.move(to: point)
        self.trackpad = trackpad
        if let direction = step.direction {
            for _ in 0..<step.arrows {
                guard emit(direction, now: now) else { return }
            }
        }
        publish()
    }

    /// Ends the touch. A non-owner gets nil, so a terminal hold it doesn't own still goes on to select.
    @discardableResult
    func end(owner: AnyObject, now: TimeInterval = CACurrentMediaTime()) -> Ending? {
        guard self.owner === owner, let trackpad else { return nil }
        if isRegripTouch, !trackpad.hasMoved {
            cancelCurrentGesture()
            return .endedRegrip
        }
        guard didSteer else {
            cancelCurrentGesture()
            return .stationary
        }
        guard source == .terminal else {
            cancelCurrentGesture()
            return .steered
        }
        self.trackpad = nil
        isRegripTouch = false
        regripUntil = now + Self.regripWindow
        publish()
        regripDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.regripWindow))
            guard !Task.isCancelled, let self, self.trackpad == nil else { return }
            self.cancelCurrentGesture()
        }
        return .steered
    }

    /// Ends the gesture, or the re-grip window after it, without anything further.
    @discardableResult
    func cancel(owner: AnyObject) -> Bool {
        guard self.owner === owner else { return false }
        cancelCurrentGesture()
        return true
    }

    private typealias FeedbackState = GhosttyKeyboardCursorTrackpad.FeedbackState

    private func emit(_ direction: GhosttyKeyboardCursorTrackpad.Direction, now: TimeInterval) -> Bool {
        didSteer = true
        guard sendKeyEvent?(GhosttySurfaceKeyEvent(keyCode: direction.keyCode)) == true else {
            cancelCurrentGesture()
            return false
        }
        arrowsSent += 1
        if now - lastArrowHapticAt >= Self.arrowHapticSpacing {
            lastArrowHapticAt = now
            playHaptic(.arrowSent)
        }
        return true
    }

    /// The stick's state, built from the gesture's own: while the re-grip window is open it fades.
    private func publish() {
        let state = FeedbackState(
            anchor: anchor,
            direction: trackpad?.direction,
            progress: trackpad?.progress ?? 0,
            arrowsSent: arrowsSent,
            fadeOut: regripUntil == nil ? nil : Self.regripWindow
        )
        guard feedback.state != state else { return }
        feedback.state = state
    }

    private func cancelCurrentGesture() {
        trackpad = nil
        regripDeadline?.cancel()
        regripDeadline = nil
        regripUntil = nil
        isRegripTouch = false
        owner = nil
        sendKeyEvent = nil
        anchor = nil
        arrowsSent = 0
        didSteer = false
        publish()
    }
}

private extension GhosttyKeyboardCursorTrackpad.Direction {
    var keyCode: GhosttySurfaceKeyEvent.KeyCode {
        switch self {
        case .up: .arrowUp
        case .down: .arrowDown
        case .left: .arrowLeft
        case .right: .arrowRight
        }
    }
}
