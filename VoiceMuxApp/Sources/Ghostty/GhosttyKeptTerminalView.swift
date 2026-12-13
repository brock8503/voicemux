import SwiftUI
import UIKit

/// The previous terminal kept across a reconnect, at full strength under the reconnecting status. It scrolls
/// through its history like the live terminal, and a tap brings up the keyboard for the held input; nothing in it
/// reaches a session: keys, mouse reports and pane selection all go nowhere.
struct GhosttyKeptTerminalView: View {
    let terminal: GhosttyKeptTerminal
    let terminalTheme: TerminalTheme
    let onTap: (_ shouldShowKeyboard: Bool) -> Void
    /// The screen's cover and position bar, as for its own viewport (`GhosttyCompositeViewportView.coverHeight`).
    var coverHeight: CGFloat = 0
    var positionBarBottom: CGFloat = 0
    /// The screen's width factor and pan, as for its own viewport, so the kept panes sit where the live ones did.
    var widthFactor: CGFloat = 1
    var horizontalPan: GhosttyTerminalHorizontalPan? = nil

    var body: some View {
        GhosttyCompositeViewportRepresentable(
            surfaceLookup: terminal.surfaceLookup,
            projection: terminal.viewport,
            terminalTheme: terminalTheme,
            trackpadDriver: GhosttyKeyboardCursorTrackpadDriver(),
            onSurfaceTap: { _, shouldShowKeyboard in onTap(shouldShowKeyboard) },
            onPreviewSelection: nil,
            onWindowSwipe: nil,
            sendKeyEventToSurface: { _, _ in false },
            isMouseCaptured: { _ in false },
            submitMouseButton: nil,
            submitMousePosition: nil,
            submitMouseScroll: nil,
            selectionSource: nil,
            coverHeight: coverHeight,
            positionBarBottom: positionBarBottom,
            widthFactor: widthFactor,
            horizontalPan: horizontalPan,
            reclaimsSurfaces: true,
            onViewMade: { terminal.shownView = $0 }
        )
        .accessibilityIdentifier("terminal.keptTerminal")
    }
}
