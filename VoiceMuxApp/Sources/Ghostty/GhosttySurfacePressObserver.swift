import UIKit

/// Watches one finger from the moment it touches down, without ever recognizing, so it takes nothing from the
/// view's other gestures: it reports the touch going down, moving and ending, then fails. A gesture that
/// recognizes meanwhile (a long press, a scroll) fails it too, which ends the touch here.
final class GhosttySurfacePressObserver: UIGestureRecognizer {
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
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
