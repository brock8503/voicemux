import SwiftUI

/// Hides a view, keeping its place in the layout, while `isHidden`: out of sight, out of touch, and out of
/// VoiceOver's reach. `accessibilityHidden(_:)` alone isn't enough under a non-modal sheet: a view that is an
/// element containing its children (`accessibilityElement(children: .contain)`) stayed reachable after the
/// flag turned on, while `hidden()` takes it out.
struct HiddenWhile: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if isHidden { content.hidden() } else { content }
    }
}
