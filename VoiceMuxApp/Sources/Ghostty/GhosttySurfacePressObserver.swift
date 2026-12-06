import UIKit

/// Watches one finger from the moment it touches down, without ever recognizing, so it takes nothing from the
/// view's other gestures: it reports the touch going down, moving and ending, then fails. A gesture that
/// recognizes meanwhile (a long press, a scroll) fails it too, which ends the touch here.
final class GhosttySurfacePressObserver: UIGestureRecognizer {
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
    /// The finger lifted: a tap, unless a gesture takes it. `onEnded` follows.
    var onLifted: (() -> Void)?
    var onEnded: (() -> Void)?
    private var isTracking = false

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !isTracking, touches.count == 1, event.allTouches?.count == 1, let touch = touches.first else {
            state = .failed
            return
        }
        isTracking = true
        onBegan?(touch.location(in: view))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard isTracking, let touch = touches.first else { return }
        onMoved?(touch.location(in: view))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if isTracking { onLifted?() }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func reset() {
        super.reset()
        guard isTracking else { return }
        isTracking = false
        onEnded?()
    }
}

/// When a press on a path or address lights it up and ticks: only for a deliberate touch on a pane at rest. A
/// touch that lands while the pane scrolls or coasts, or just after, is part of the scroll. One that lands at rest
/// waits a moment before it lights up, as a scroll view's buttons do, so a touch that turns into a swipe never
/// ticks; a tap that lifts sooner lights up as it lifts.
struct GhosttySurfacePressFeedback {
    /// How long a finger rests on a target before it lights up.
    static let settleDelay: TimeInterval = 0.12
    /// How far a finger moves before it's dragging or scrolling, not pressing.
    static let slop: CGFloat = 10
    /// How long after a scroll stops a touch still counts as part of it.
    static let scrollStopWindow: TimeInterval = 0.2

    private(set) var start: CGPoint?
    private(set) var isLit = false

    /// Whether a scroll that stopped at `stoppedAt` stopped too recently for a touch at `now` to be a press.
    static func isJustStopped(_ stoppedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let stoppedAt else { return false }
        return now - stoppedAt < scrollStopWindow
    }

    /// A finger touched down on something a tap opens. Whether to wait to light it up: not while scrolling.
    mutating func touchDown(at point: CGPoint, scrolling: Bool) -> Bool {
        isLit = false
        start = scrolling ? nil : point
        return start != nil
    }

    /// The finger moved. Whether the press is over: it moved far enough to be a drag or a scroll.
    mutating func moved(to point: CGPoint) -> Bool {
        guard let start, hypot(point.x - start.x, point.y - start.y) > Self.slop else { return false }
        end()
        return true
    }

    /// The wait is up, or the finger lifted first. Whether to light up and tick now: once, and not if the pane
    /// started scrolling meanwhile.
    mutating func light(scrolling: Bool) -> Bool {
        guard start != nil, !isLit else { return false }
        guard !scrolling else {
            end()
            return false
        }
        isLit = true
        return true
    }

    mutating func end() {
        start = nil
        isLit = false
    }
}
