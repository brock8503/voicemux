import CoreGraphics

/// Turns a pinch's scale into at most one zoom toggle per gesture: in once the
/// fingers spread past the threshold, out once they close past it.
struct GhosttyPinchZoomGesture {
    static let threshold: CGFloat = 0.25

    private var toggled = false
    /// The zoom the last toggle asked for, until the window shows it: a quick
    /// pinch out after a pinch in must not be read against the stale zoom.
    private var requestedZoom: Bool?

    /// A toggle to send for a window shown `isZoomed`: nil when there is none,
    /// or when it asks for the zoom already requested or shown.
    mutating func zoomChange(scale: CGFloat, isZoomed: Bool) -> Bool? {
        if requestedZoom == isZoomed { requestedZoom = nil }
        guard let zoomIn = update(scale: scale), zoomIn != (requestedZoom ?? isZoomed) else { return nil }
        requestedZoom = zoomIn
        return zoomIn
    }

    /// true to zoom in, false to zoom out, nil for no change.
    mutating func update(scale: CGFloat) -> Bool? {
        guard !toggled else { return nil }
        if scale >= 1 + Self.threshold {
            toggled = true
            return true
        }
        if scale <= 1 - Self.threshold {
            toggled = true
            return false
        }
        return nil
    }

    /// The window's zoom changed while no pinch was active, by this pinch or any other way: the next
    /// pinch reads the zoom shown, so the last gesture always decides.
    mutating func observeZoomChange() {
        requestedZoom = nil
    }

    mutating func reset() {
        toggled = false
    }
}
