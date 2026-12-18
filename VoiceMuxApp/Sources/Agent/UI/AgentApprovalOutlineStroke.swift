import SwiftUI
import UIKit

extension AgentHighlight {
    /// The palette entry an approval's outline is drawn in (the theme's yellow).
    static let approvalPaletteIndex = 3
    /// The palette entry an action's outline is drawn in: the theme's cyan, so the agent's own outlines differ
    /// from the focused pane's border (the accent, palette 4), an approval's yellow and red. The user picked it on
    /// 2026-12-17 from a strip of the palette's colours in every theme.
    static let actionPaletteIndex = 6

    static func paletteIndex(_ style: Style) -> Int {
        style == .approval ? approvalPaletteIndex : actionPaletteIndex
    }
}

/// The line of the agent's outlines on a pane or on the window on screen, drawn as the focused pane's box is
/// (`GhosttyPaneOutline`): on the viewport's own layer, under the bars and the dock, out to the screen's edges and
/// round its corners wherever the pane meets the window's border, and on tmux's border cell where it meets another
/// pane. An approval's is palette 3 and an action's palette 6, at the same width. The user asked on 2026-12-14 for
/// the approval outline to reach the edges "like our selected pane border does", and on 2026-12-17 for the
/// agent's own outlines (typing, reading, a window) to be "the same size as the yellow. All the way to the edge."
/// The chip and what VoiceOver reads stay with `AgentHighlightOverlay`.
struct AgentApprovalOutlineStroke: View {
    /// The panes on screen the highlights target, and whether a highlight targets the window on screen, all of it.
    let anchors: AgentHighlightViewportAnchors
    let layout: GhosttyCompositeViewportLayout

    private var panes: [String: UUID] { anchors.panes }
    private var outlinesShownWindow: Bool { anchors.offersShownWindow }
    private var projection: GhosttyTerminalViewportPresentationProjection { anchors.projection }
    private var size: CGSize { anchors.size }

    @Environment(\.agentHighlights) private var highlights
    @Environment(\.voicemuxAppTheme) private var environmentTheme

    private var theme: TerminalTheme { environmentTheme ?? TerminalSettings.default.theme }

    var body: some View {
        let lines = Self.lines(highlights: highlights, panes: panes, wholeWindow: outlinesShownWindow)
        if !lines.isEmpty {
            GeometryReader { proxy in
                let screen = Self.screen(size: size, globalMinX: proxy.frame(in: .global).minX)
                // Approvals last, so an approval's line is on top where it meets an action's.
                ForEach([AgentHighlight.Style.action, .approval], id: \.self) { style in
                    let mine = lines.filter { $0.style == style }
                    let strokes = Self.strokes(
                        surfaces: mine.compactMap(\.surface), wholeWindow: mine.contains { $0.surface == nil },
                        projection: projection, layout: layout, screen: screen
                    )
                    let ink = theme.paletteColor(AgentHighlight.paletteIndex(style))
                    ForEach(Array(strokes.enumerated()), id: \.offset) { _, stroke in
                        Path(stroke.path).stroke(
                            ink, style: StrokeStyle(lineWidth: GhosttyPaneOutline.width, lineJoin: .miter)
                        )
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A line to draw: around a pane's surface, or around the window on screen when `surface` is nil.
    struct Line: Equatable {
        let surface: UUID?
        let style: AgentHighlight.Style
    }

    /// The lines `highlights` draw on the viewport: one around each pane on screen they target, in `panes`, and one
    /// around the window on screen when `wholeWindow` (a highlight targets it). A place an approval targets takes
    /// the approval's colour alone; the window takes it when an approval targets a window, which only the window on
    /// screen can be while the window is outlined whole, as the agent waits on the approval meanwhile.
    static func lines(highlights: [AgentHighlight], panes: [String: UUID], wholeWindow: Bool) -> [Line] {
        var lines: [Line] = []
        for highlight in highlights {
            guard case .pane(let id) = highlight.target, let surface = panes[id] else { continue }
            if let index = lines.firstIndex(where: { $0.surface == surface }) {
                if highlight.style == .approval { lines[index] = Line(surface: surface, style: .approval) }
            } else {
                lines.append(Line(surface: surface, style: highlight.style))
            }
        }
        if wholeWindow {
            let approval = highlights.contains { highlight in
                guard highlight.style == .approval, case .window = highlight.target else { return false }
                return true
            }
            lines.append(Line(surface: nil, style: approval ? .approval : .action))
        }
        return lines
    }

    /// The box for `surface`, the box the focused pane's outline would draw were that pane focused; a window with
    /// one pane shown (nothing split, or a pane zoomed) is boxed all round, along the window's border.
    static func outline(
        for surface: UUID?,
        projection: GhosttyTerminalViewportPresentationProjection
    ) -> GhosttyPaneOutline? {
        guard let grid = projection.windowGrid else { return nil }
        if let surface {
            guard projection.panes.contains(where: { $0.id == surface && $0.visibleFrame != nil }) else { return nil }
            let focused = projection.panes.map {
                GhosttyTerminalViewportPresentationProjection.Pane(
                    id: $0.id, normalFrame: $0.normalFrame, visibleFrame: $0.visibleFrame, isFocused: $0.id == surface,
                    currentCommand: $0.currentCommand, currentPath: $0.currentPath
                )
            }
            if let box = GhosttyPaneSeparatorLayout.outline(for: focused) { return box }
        }
        return GhosttyPaneOutline(
            left: 0, top: 0, right: CGFloat(grid.columns), bottom: CGFloat(grid.rows),
            windowEdges: [.left, .top, .right, .bottom]
        )
    }

    /// The lines to draw, in the viewport's coordinates, on a screen that is `screen` in them.
    static func strokes(
        surfaces: [UUID],
        wholeWindow: Bool,
        projection: GhosttyTerminalViewportPresentationProjection,
        layout: GhosttyCompositeViewportLayout,
        screen: (rect: CGRect, cornerRadius: CGFloat)
    ) -> [GhosttyPaneOutline.Stroke] {
        let boxes = (wholeWindow ? [outline(for: nil, projection: projection)] : [])
            + surfaces.map { outline(for: $0, projection: projection) }
        var strokes: [GhosttyPaneOutline.Stroke] = []
        for box in boxes.compactMap({ $0 }) {
            let stroke = box.stroke(
                origin: layout.origin, cellSize: layout.cellSize, screen: screen.rect,
                displayCornerRadius: screen.cornerRadius
            )
            if !strokes.contains(stroke) { strokes.append(stroke) }
        }
        return strokes
    }

    /// The screen in the viewport's coordinates, measured as the focused pane's outline measures it
    /// (`GhosttySingleViewportView.placeOutline`): across, the window's width; down, from the screen's top edge to
    /// its bottom edge, which the overscans measure from the viewport. With it, the screen's corner radius.
    @MainActor
    static func screen(size: CGSize, globalMinX: CGFloat) -> (rect: CGRect, cornerRadius: CGFloat) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        let rect = CGRect(
            x: -globalMinX,
            y: -TerminalTopOverscan.points,
            width: window?.bounds.width ?? size.width,
            height: size.height + TerminalTopOverscan.points + TerminalBottomOverscan.points
        )
        guard let window else { return (rect, 0) }
        let radius = DisplayCornerRadius.points(
            portraitSize: window.screen.bounds.size,
            scale: window.screen.scale,
            isPad: window.traitCollection.userInterfaceIdiom == .pad,
            hasHomeIndicator: window.safeAreaInsets.bottom > 0
        )
        return (rect, radius)
    }
}

extension AgentOutline {
    /// An outline on a pane or on the window on screen has its line drawn on the viewport's layer
    /// (`AgentApprovalOutlineStroke`), so the overlay keeps only its chip and what VoiceOver reads.
    var drawsLineOnViewport: Bool { place != .windowTab }

    /// The widest the chip may be in a place of `size`: inside it, 3 pt in from each side, so a narrow split pane at
    /// a large text size shrinks the chip rather than pushing it off the screen's left edge (tf113, "eeds
    /// approval"). Over a window's tab it sits on top of the tab, at its own width.
    func chipMaxWidth(in size: CGSize) -> CGFloat {
        chipKeepsItsWidth ? .infinity : max(size.width - 6, 0)
    }

    var chipKeepsItsWidth: Bool { place == .windowTab }
}

extension View {
    /// An outline's chip at its width for a place of `size` (`AgentOutline.chipMaxWidth`), its height its own. The
    /// frame takes the place's width less 6 whenever the chip is narrower, so the chip keeps to its trailing edge:
    /// centred in it, a chip that fits left the place's corner (review-bf, 48a3c661).
    func agentChipWidth(_ outline: AgentOutline, in size: CGSize) -> some View {
        frame(maxWidth: outline.chipMaxWidth(in: size), alignment: .trailing)
            .fixedSize(horizontal: outline.chipKeepsItsWidth, vertical: true)
    }
}
