import Observation
import SwiftUI

/// Whether the screen offers its scroll to bottom button for the focused pane.
enum GhosttyScrollToBottomButton {
    /// Shown while the pane's own viewport sits above its newest row. A pane whose scrolling doesn't move
    /// its viewport (a full-screen app on the alternate screen, or one that reads the mouse) has nothing
    /// to return to, so the button stays hidden for it.
    static func isVisible(
        scrollState: GhosttySurfaceScrollState,
        route: GhosttySurfaceScrollRoute,
        isSuppressed: Bool
    ) -> Bool {
        !isSuppressed && route == .viewport && scrollState.rowsAboveBottom > 0
    }
}

/// Follows the focused pane's surface, so the button changes as the pane scrolls or output moves its
/// bottom, both of which the surface reports, without polling.
@MainActor
@Observable
final class GhosttyScrollToBottomTracker {
    private(set) var isScrolledUp = false
    @ObservationIgnored private weak var surface: GhosttyManagedSurface?

    func track(_ next: GhosttyManagedSurface?) {
        if next !== surface {
            surface?.onScrollPositionChange = nil
            surface = next
            next?.onScrollPositionChange = { [weak self, weak next] in
                guard let self, self.surface === next else { return }
                self.update()
            }
        }
        update()
    }

    func scrollToBottom() {
        surface?.scrollViewportToBottom()
        update()
    }

    private func update() {
        let scrolledUp = surface.map {
            GhosttyScrollToBottomButton.isVisible(
                scrollState: $0.scrollState,
                route: $0.scrollRoute,
                isSuppressed: false
            )
        } ?? false
        if scrolledUp != isScrolledUp { isScrolledUp = scrolledUp }
    }
}

struct GhosttyScrollToBottomButtonView: View {
    let isVisible: Bool
    let action: () -> Void

    var body: some View {
        ZStack {
            if isVisible {
                Button(action: action) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scroll to bottom")
                .accessibilityIdentifier("terminal.scrollToBottom")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isVisible)
    }
}
