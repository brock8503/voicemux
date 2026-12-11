import Foundation
import UIKit

/// What a gesture on the viewport asks of the screen: a tap on a pane, a picked preview, a swipe to another window,
/// a pinch zoom (nil turns pinch zoom off) and a finished resize-handle drag (nil hides the handles).
struct GhosttyViewportGestures {
    let onSurfaceTap: ((UUID, Bool) -> Void)?
    let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    let onWindowSwipe: ((GhosttyRuntimeSelectionDirection) -> Void)?
    let onPinchZoom: ((Bool) -> Void)?
    let onResizePane: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)?
}

/// What reaches a pane's session from the viewport: keys, mouse reports while a program captures the mouse, and the
/// selection's reads from the pane's history.
struct GhosttyViewportPaneInput {
    let sendKeyEventToSurface: (GhosttySurfaceKeyEvent, UUID) -> Bool
    let isMouseCaptured: (UUID) -> Bool
    let submitMouseButton: ((UUID, GhosttySurfaceMouseButtonEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let selectionSource: GhosttyTerminalSelectionSource?
}
