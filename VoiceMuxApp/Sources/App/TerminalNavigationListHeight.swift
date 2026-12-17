import SwiftUI

/// How tall the navigation menu's list of rows may be: what's left below its header, at most `usualCap`, so a
/// long list scrolls instead of covering the screen. At accessibility text sizes a row is several times taller,
/// so the cap would leave only three or four rows; there the list takes all the room it has.
struct TerminalNavigationListHeight: ViewModifier {
    static let usualCap: CGFloat = 420

    /// The room below the header.
    let available: CGFloat
    /// One row: the list is never shorter.
    let minimum: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func maxHeight(available: CGFloat, minimum: CGFloat, isAccessibilitySize: Bool) -> CGFloat {
        max(minimum, isAccessibilitySize ? available : min(usualCap, available))
    }

    func body(content: Content) -> some View {
        content.frame(maxHeight: Self.maxHeight(
            available: available,
            minimum: minimum,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        ))
    }
}
