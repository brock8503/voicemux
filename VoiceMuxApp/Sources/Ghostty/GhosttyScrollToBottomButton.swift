import Observation
import SwiftUI

/// Whether the screen offers its scroll to bottom button for the focused pane.
enum GhosttyScrollToBottomButton {
    /// Shown while the pane's own viewport sits above its newest row. A pane whose scrolling doesn't move
    /// its viewport (a full-screen app on the alternate screen, or one that reads the mouse) has nothing
    /// to return to, so the button stays hidden for it. With the tall screen, a rest in the grid's region above
    /// the followed bottom (`gridRowsAboveBottom`, Ghostty's viewport at its own bottom) is above it too, as is a
    /// rest in the slide's room (`restsInSlide`).
    static func isVisible(
        scrollState: GhosttySurfaceScrollState,
        route: GhosttySurfaceScrollRoute,
        isSuppressed: Bool,
        gridRowsAboveBottom: UInt64 = 0,
        restsInSlide: Bool = false
    ) -> Bool {
        !isSuppressed && route == .viewport
            && (scrollState.rowsAboveBottom > 0 || gridRowsAboveBottom > 0 || restsInSlide)
    }
}

/// Follows the focused pane's surface, so the button changes as the pane scrolls or output moves its
/// bottom, both of which the surface reports, without polling.
@MainActor
@Observable
final class GhosttyScrollToBottomTracker {
    private(set) var isScrolledUp = false
    #if DEBUG
    /// For UI tests that ask for it (VOICEMUX_UI_TEST_SCROLL_POSITION): the focused pane's rows above its bottom,
    /// its rows in all, and the text of its top row on screen, "rows/total|text". Reading the rows on every scroll
    /// would slow scrolling, so nothing else pays for it.
    private(set) var positionDescription = ""
    static let describesPosition = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SCROLL_POSITION"] == "1"
    #endif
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
                isSuppressed: false,
                gridRowsAboveBottom: $0.rowsAboveFollowedBottom,
                restsInSlide: $0.restsInSlide
            )
        } ?? false
        if scrolledUp != isScrolledUp { isScrolledUp = scrolledUp }
        #if DEBUG
        guard Self.describesPosition else { return }
        let position = surface.map { surface in
            let top = surface.readViewportRowsForTesting()?.first ?? ""
            return "\(surface.scrollState.rowsAboveBottom)/\(surface.scrollState.total)|\(top)"
        } ?? ""
        if position != positionDescription { positionDescription = position }
        #endif
    }
}

struct GhosttyScrollToBottomButtonView: View {
    let isVisible: Bool
    let action: () -> Void

    var body: some View {
        ZStack {
            if isVisible {
                Button {
                    #if DEBUG
                    GhosttyScrollFrameProbe.shared.noteUserAction()
                    #endif
                    action()
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 30))
                        // A solid disc in the secondary color with the arrow cut in the background's, so it reads
                        // over busy text and blank space alike, in a light theme or a dark one.
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(uiColor: .systemBackground), Color.secondary.opacity(0.85))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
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
