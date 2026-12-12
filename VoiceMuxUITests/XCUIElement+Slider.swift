import XCTest

extension XCUIElement {
    /// Drags this slider's thumb past its track's trailing end, where the slider can only stop at its top value.
    /// `adjust(toNormalizedSliderPosition: 1)` drags to the track's end itself, and lands a step short on a loaded
    /// Mac. The drag is slow and held at its end, so the thumb has caught up with the finger when it lifts.
    func dragToItsTop() {
        // The thumb's center runs from half a thumb in from the frame's leading edge to half a thumb in from its
        // trailing edge.
        let thumbRadius: CGFloat = 14
        let track = frame.width - 2 * thumbRadius
        let origin = coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let thumb = origin.withOffset(CGVector(dx: thumbRadius + normalizedSliderPosition * track, dy: 0))
        let pastTheEnd = origin.withOffset(CGVector(dx: frame.width + 16, dy: 0))
        thumb.press(forDuration: 0.1, thenDragTo: pastTheEnd, withVelocity: .slow, thenHoldForDuration: 0.5)
    }
}
