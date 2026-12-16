import SwiftUI

extension View {
    /// Lays this out left to right in any language, as a terminal's own text is. Mirrored in a right-to-left
    /// language, a "session › window › pane" title puts its parts and their "›" out of order, and a mock
    /// terminal's lines hang from the right edge.
    func terminalReadsLeftToRight() -> some View {
        environment(\.layoutDirection, .leftToRight)
    }
}
