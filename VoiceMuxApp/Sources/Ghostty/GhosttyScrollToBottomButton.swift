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

/// The rows output added below the view while it is off the pane's followed bottom, which the scroll to bottom button
/// counts ("8 new"). Only output counts: the newest row moving on (`newestRow`) while the view doesn't show the
/// followed bottom. The user's own scrolling moves the view, not the newest row. The count goes back to 0 when the
/// followed bottom shows again (the pane follows it, the button, typing). A resize or a clear renumbers the rows, and
/// the count goes on from there. A screen that isn't full yet, or a full scrollback that drops its oldest rows, adds
/// no row to Ghostty's history, so output there isn't counted.
struct GhosttyNewRowsBelow: Equatable {
    private(set) var count: UInt64 = 0
    private var newest: UInt64?
    private var rows: UInt64?

    /// The pane's newest row, counted from its oldest: Ghostty's bottom viewport row (`maxRow`) and, with the tall
    /// grid, the rows it travelled up to show (`travelRows`).
    static func newestRow(maxRow: UInt64, travelRows: UInt64) -> UInt64 { maxRow + travelRows }

    /// Takes the pane as it is now: its newest row, its rows on screen (`len`), and whether the view shows the
    /// followed bottom. True when the count changed.
    @discardableResult
    mutating func update(newestRow: UInt64, rows: UInt64, showsFollowedBottom: Bool) -> Bool {
        let before = count
        if showsFollowedBottom {
            count = 0
        } else if let newest, self.rows == rows, newestRow > newest {
            count += newestRow - newest
        }
        newest = newestRow
        self.rows = rows
        return count != before
    }

    /// The pane went to its followed bottom on the user's word (the button, typing). True when the count changed.
    @discardableResult
    mutating func reset(newestRow: UInt64, rows: UInt64) -> Bool {
        update(newestRow: newestRow, rows: rows, showsFollowedBottom: true)
    }

    /// What the button says: nil with no new lines, else the count, at most "99+".
    static func label(_ count: UInt64) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+ new" : "\(count) new"
    }
}

/// Follows the focused pane's surface, so the button changes as the pane scrolls or output moves its
/// bottom, both of which the surface reports, without polling.
@MainActor
@Observable
final class GhosttyScrollToBottomTracker {
    private(set) var isScrolledUp = false
    /// The rows output added below the focused pane's view since it left the followed bottom (`GhosttyNewRowsBelow`).
    private(set) var newRowsBelow: UInt64 = 0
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
        let newRows = scrolledUp ? surface?.newRowsBelow ?? 0 : 0
        if newRows != newRowsBelow { newRowsBelow = newRows }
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
    /// Rows output added below the view (`GhosttyNewRowsBelow`): with any, the button says how many.
    var newRows: UInt64 = 0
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
                    if let text = GhosttyNewRowsBelow.label(newRows) {
                        // The disc's colors as a pill, so a count reads the same way over any text.
                        Label(text, systemImage: "arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .background(Capsule().fill(Color.secondary.opacity(0.85)))
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            .contentShape(Capsule())
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 30))
                            // A solid disc in the secondary color with the arrow cut in the background's, so it reads
                            // over busy text and blank space alike, in a light theme or a dark one.
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color(uiColor: .systemBackground), Color.secondary.opacity(0.85))
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(newRows > 0 ? "Scroll to bottom, \(newRows) new lines" : "Scroll to bottom")
                .accessibilityValue("\(newRows)")
                .accessibilityIdentifier("terminal.scrollToBottom")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isVisible)
        .animation(.easeOut(duration: 0.2), value: newRows > 0)
    }
}
