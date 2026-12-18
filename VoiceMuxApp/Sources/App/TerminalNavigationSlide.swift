import SwiftUI

/// How far a menu row has slid toward its Edit button, 0 to 1: the row's go-to arrow and number fade out as it
/// slides, so no half of "1:" is left standing at the menu's edge.
private struct TerminalNavigationSlideKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var terminalNavigationSlide: CGFloat {
        get { self[TerminalNavigationSlideKey.self] }
        set { self[TerminalNavigationSlideKey.self] = newValue }
    }
}
