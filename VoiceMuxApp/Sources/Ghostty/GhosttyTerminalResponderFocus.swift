import Observation

/// Whether the terminal's key input view is first responder. The screen reads it only in its handlers, never while
/// it lays out, so it is kept in an observed class rather than the screen's state: the keyboard coming and going
/// no longer runs the whole screen's body again for it. Views that show it, such as the UI tests' marker, read it
/// in their own bodies.
@MainActor
@Observable
final class GhosttyTerminalResponderFocus {
    var isFirstResponder = false
}
