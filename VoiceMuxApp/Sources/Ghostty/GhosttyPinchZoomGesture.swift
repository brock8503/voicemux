import CoreGraphics
import UIKit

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

    /// What a pinch does on the terminal.
    enum Action: Equatable {
        /// A wide window's sideways glide stops: two fingers never pan and pinch at once.
        case stopGlide
        /// Zoom the window's selected pane in (true) or show every pane (false).
        case zoom(Bool)
    }

    /// What the pinch reaching `state` at `scale` does, on a window shown `isZoomed`. It is the same at every
    /// terminal width: wider than the screen a pinch zooms the pane as it does at the screen's width, and its start
    /// stops the sideways glide.
    mutating func action(for state: UIGestureRecognizer.State, scale: CGFloat, isZoomed: Bool) -> Action? {
        switch state {
        case .began:
            return .stopGlide
        case .changed:
            return zoomChange(scale: scale, isZoomed: isZoomed).map(Action.zoom)
        case .ended, .cancelled, .failed:
            reset()
            return nil
        default:
            return nil
        }
    }
}
