import CoreGraphics
import Foundation

/// Presentation is established by the pane owner, never inferred from topology.
enum TerminalPanePresentation: Equatable, Sendable {
    case pending
    /// The pane's terminal and renderer are live, but it hasn't published a frame: a pane draws only
    /// while its session is shown.
    case awaitingFrame
    case ready
    case failed(TerminalDisconnectReason)
}

struct TerminalReadinessSnapshot: Equatable, Sendable {
    let phase: GhosttyTerminalRuntimePhase
    let transportWritable: Bool
    let topLevelCount: Int
    let selectedActiveLeafID: UUID?
    let selectedPanePresentation: TerminalPanePresentation
    /// Whether the root shows the session.
    let isShown: Bool
    /// Whether one of the session's panes has drawn a frame, so the screen has shown the session.
    let sessionHasDrawn: Bool

    init(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool,
        topLevelCount: Int,
        selectedActiveLeafID: UUID?,
        selectedPanePresentation: TerminalPanePresentation = .pending,
        isShown: Bool = true,
        sessionHasDrawn: Bool = false
    ) {
        precondition(topLevelCount >= 0, "topLevelCount must be non-negative")
        self.phase = phase
        self.transportWritable = transportWritable
        self.topLevelCount = topLevelCount
        self.selectedActiveLeafID = selectedActiveLeafID
        self.selectedPanePresentation = selectedPanePresentation
        self.isShown = isShown
        self.sessionHasDrawn = sessionHasDrawn
    }

    var hasFocusedSurface: Bool {
        selectedActiveLeafID != nil
    }
}

enum TerminalReadinessProjector {
    static func snapshot(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool,
        topLevelCount: Int,
        selectedActiveLeafID: UUID?,
        selectedPanePresentation: TerminalPanePresentation = .pending,
        isShown: Bool = true,
        sessionHasDrawn: Bool = false
    ) -> TerminalReadinessSnapshot {
        TerminalReadinessSnapshot(
            phase: phase,
            transportWritable: transportWritable,
            topLevelCount: topLevelCount,
            selectedActiveLeafID: selectedActiveLeafID,
            selectedPanePresentation: selectedPanePresentation,
            isShown: isShown,
            sessionHasDrawn: sessionHasDrawn
        )
    }

    static func runtimeState(_ snapshot: TerminalReadinessSnapshot) -> TerminalRuntimeState {
        switch snapshot.phase {
        case .idle, .starting:
            return .connecting
        case .running:
            if case .failed(let reason) = snapshot.selectedPanePresentation {
                return .disconnected(reason)
            }
            return isConnected(snapshot) ? .connected : .connecting
        case .failed(let message, let reason):
            return .disconnected(
                reason ?? TerminalDisconnectReason(kind: .unknown, message: message)
            )
        }
    }

    static func isInputAvailable(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        isInputAvailable(
            phase: snapshot.phase,
            hasFocusedSurface: snapshot.hasFocusedSurface && snapshot.selectedPanePresentation == .ready
        )
    }

    static func isInputAvailable(
        phase: GhosttyTerminalRuntimePhase,
        hasFocusedSurface: Bool
    ) -> Bool {
        phase == .running && hasFocusedSurface
    }

    static func isTransportAvailableForInput(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        isTransportAvailableForInput(
            phase: snapshot.phase,
            transportWritable: snapshot.transportWritable
        )
    }

    static func isTransportAvailableForInput(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool
    ) -> Bool {
        phase == .running && transportWritable
    }

    static func canSubmitInput(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        canSubmitInput(
            phase: snapshot.phase,
            transportWritable: snapshot.transportWritable,
            hasFocusedSurface: snapshot.hasFocusedSurface && snapshot.selectedPanePresentation == .ready
        )
    }

    static func uiTestInputReady(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        canSubmitInput(snapshot)
    }

    static func canSubmitInput(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool,
        hasFocusedSurface: Bool
    ) -> Bool {
        isInputAvailable(phase: phase, hasFocusedSurface: hasFocusedSurface)
            && isTransportAvailableForInput(phase: phase, transportWritable: transportWritable)
    }

    static func isWaitingForPanes(
        phase: GhosttyTerminalRuntimePhase,
        topLevelCount: Int
    ) -> Bool {
        precondition(topLevelCount >= 0, "topLevelCount must be non-negative")
        return phase == .running && topLevelCount == 0
    }

    static func isTerminalStatusReady(
        _ snapshot: TerminalReadinessSnapshot,
        commandFailureMessage: String?
    ) -> Bool {
        canSubmitInput(snapshot) && snapshot.topLevelCount > 0
            && commandFailureMessage == nil
    }

    /// The session on screen is connected once its focused pane can take input. A session that isn't
    /// shown draws nothing, so its focused pane only has to be live.
    private static func isConnected(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        if snapshot.isShown {
            return isTerminalStatusReady(snapshot, commandFailureMessage: nil)
        }
        let paneIsLive = snapshot.selectedPanePresentation == .ready
            || snapshot.selectedPanePresentation == .awaitingFrame
        return canSubmitInput(
            phase: snapshot.phase,
            transportWritable: snapshot.transportWritable,
            hasFocusedSurface: snapshot.hasFocusedSurface && paneIsLive
        ) && snapshot.topLevelCount > 0
    }

    static func shouldTraceTerminalReady(_ snapshot: TerminalReadinessSnapshot) -> Bool {
        isTerminalStatusReady(snapshot, commandFailureMessage: nil)
    }

    static func terminalReadyTraceFields(
        _ snapshot: TerminalReadinessSnapshot,
        managedSurfaceCount: Int,
        workspaceID: UUID
    ) -> [String: String] {
        precondition(managedSurfaceCount >= 0, "managedSurfaceCount must be non-negative")
        return [
            "topLevels": "\(snapshot.topLevelCount)",
            "managedSurfaces": "\(managedSurfaceCount)",
            "workspaceID": workspaceID.uuidString,
            "phase": traceValue(for: snapshot.phase),
            "transportWritable": "\(snapshot.transportWritable)",
            "selectedActiveLeafID": ghosttyDiagnosticShortID(snapshot.selectedActiveLeafID),
        ]
    }

    private static func traceValue(for phase: GhosttyTerminalRuntimePhase) -> String {
        switch phase {
        case .idle:
            "idle"
        case .starting:
            "starting"
        case .running:
            "running"
        case .failed:
            "failed"
        }
    }
}

struct GhosttyTerminalInteractionProjection: Equatable, Sendable {
    let isInputAvailable: Bool
    let hasFocusedSurface: Bool
    let selectedActiveLeafID: UUID?
    let selectedWindowIndex: Int?
    let windowCount: Int
    let paneCount: Int
    let isWaitingForPanes: Bool
}

enum GhosttyTerminalStatusOverlayProjection: Equatable, Sendable {
    case starting
    case commandFailure(String)
    /// Something a program did that the user should know, such as a copy.
    case notice(String)
    /// The screen is going to the named tab, and still shows the one before until it has drawn.
    case switching(String)
    /// A new connection is coming up for a session that was on screen, which still shows its last screen.
    case reconnecting
    case waitingForPanes(debugStatus: String, registryDebugSummary: String)
    /// The focused pane hasn't drawn its first frame, in a session that has drawn: a switch to a pane of a zoomed
    /// window that wasn't on screen holds the frame before it (`GhosttyRedrawSettle`), so nothing is said.
    case awaitingPaneFrame
    case ready
    case failed(message: String, reason: TerminalDisconnectReason?)
}

struct GhosttyTerminalScreenPresentationProjection: Equatable {
    let readiness: TerminalReadinessSnapshot
    let interaction: GhosttyTerminalInteractionProjection
    let viewport: GhosttyTerminalViewportPresentationProjection
    let statusOverlay: GhosttyTerminalStatusOverlayProjection
}

struct GhosttyTerminalGridSize: Equatable, Sendable {
    let columns: UInt32
    let rows: UInt32
}

struct GhosttyTerminalGridRect: Equatable, Sendable {
    let x: UInt32
    let y: UInt32
    let columns: UInt32
    let rows: UInt32
}

/// A line the screen draws over the space between or around panes, in window-grid cells, laid out as
/// tmux lays out the lines between its panes.
struct GhosttyPaneLine: Equatable, Sendable {
    enum Orientation: Equatable, Sendable {
        case vertical
        case horizontal
    }

    enum Ink: Equatable, Sendable {
        /// The theme's separator colour.
        case separator
        /// The app's accent, which marks the focused pane.
        case focus
        case color(red: UInt8, green: UInt8, blue: UInt8)
    }

    enum Cap: Equatable, Sendable {
        /// The line stops at `start` and `end`.
        case butt
        /// Each end reaches half the line's width further, so two lines that end in the middle of one
        /// cell, as a box's corner does, meet without a notch.
        case square
    }

    let orientation: Orientation
    /// The middle of the line across it: a column for a vertical line, a row for a horizontal one.
    let position: CGFloat
    let start: CGFloat
    let end: CGFloat
    let ink: Ink
    /// In points.
    let width: CGFloat
    let cap: Cap
    func frame(origin: CGPoint, cellSize: CGSize) -> CGRect {
        let overhang = cap == .square ? width / 2 : 0
        switch orientation {
        case .vertical:
            return CGRect(
                x: origin.x + position * cellSize.width - width / 2,
                y: origin.y + start * cellSize.height - overhang,
                width: width,
                height: (end - start) * cellSize.height + 2 * overhang
            )
        case .horizontal:
            return CGRect(
                x: origin.x + start * cellSize.width - overhang,
                y: origin.y + position * cellSize.height - width / 2,
                width: (end - start) * cellSize.width + 2 * overhang,
                height: width
            )
        }
    }
}

/// The accent box around the focused pane of a split window. Its sides are in window-grid cells. A side
/// on the window's border (`windowEdges`) runs, when it is the top or bottom, out to the screen's edge under
/// the bars and the toolbar, where the pane's rows are drawn too (`TerminalTopOverscan`,
/// `TerminalBottomOverscan`); a corner between two such sides follows the screen's rounded corner.
struct GhosttyPaneOutline: Equatable, Sendable {
    struct Edges: OptionSet, Equatable, Sendable {
        let rawValue: UInt8
        static let left = Edges(rawValue: 1 << 0)
        static let top = Edges(rawValue: 1 << 1)
        static let right = Edges(rawValue: 1 << 2)
        static let bottom = Edges(rawValue: 1 << 3)
    }

    /// The stroke's width in points.
    static let width: CGFloat = GhosttyPaneSeparatorLayout.focusedSeparatorWidth

    let left: CGFloat
    let top: CGFloat
    let right: CGFloat
    let bottom: CGFloat
    let windowEdges: Edges

    /// The stroke's middle, in the screen's coordinates, and each corner's radius along that middle.
    struct Stroke: Equatable {
        let rect: CGRect
        let topLeft: CGFloat
        let topRight: CGFloat
        let bottomRight: CGFloat
        let bottomLeft: CGFloat

        var path: CGPath {
            let path = CGMutablePath()
            let r = rect
            path.move(to: CGPoint(x: r.minX + topLeft, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX - topRight, y: r.minY))
            path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: topRight)
            path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - bottomRight))
            path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: bottomRight)
            path.addLine(to: CGPoint(x: r.minX + bottomLeft, y: r.maxY))
            path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: bottomLeft)
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + topLeft))
            path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: topLeft)
            path.closeSubpath()
            return path
        }
    }

    /// The stroke for a grid laid out at `origin` with `cellSize`, in a screen whose bounds are `screen` in the
    /// same coordinates and whose corners are rounded by `displayCornerRadius`. The whole stroke stays inside
    /// the screen: a side on the window's left or right border lies half a line inside the canvas, as the
    /// other lines do; one on its top or bottom border half a line inside the screen. An inner side stays on
    /// tmux's border cell, and its corners stay square so they meet the straight separators they lie on. A
    /// corner on the screen's corner is concentric with it, inside it by the stroke's farther distance from
    /// the screen's two edges there, so no part of the stroke falls off the rounded display.
    func stroke(origin: CGPoint, cellSize: CGSize, screen: CGRect, displayCornerRadius: CGFloat) -> Stroke {
        let half = Self.width / 2
        let minX = origin.x + left * cellSize.width + (windowEdges.contains(.left) ? half : 0)
        let maxX = origin.x + right * cellSize.width - (windowEdges.contains(.right) ? half : 0)
        let minY = windowEdges.contains(.top) ? screen.minY + half : origin.y + top * cellSize.height
        let maxY = windowEdges.contains(.bottom) ? screen.maxY - half : origin.y + bottom * cellSize.height
        let rect = CGRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
        let limit = min(rect.width, rect.height) / 2
        func radius(_ horizontal: Edges, _ vertical: Edges, dx: CGFloat, dy: CGFloat) -> CGFloat {
            guard displayCornerRadius > 0, windowEdges.contains(horizontal), windowEdges.contains(vertical) else { return 0 }
            let outer = displayCornerRadius - max(dx, dy, 0)
            return min(max(outer - half, 0), limit)
        }
        let leftGap = rect.minX - half - screen.minX
        let rightGap = screen.maxX - (rect.maxX + half)
        let topGap = rect.minY - half - screen.minY
        let bottomGap = screen.maxY - (rect.maxY + half)
        return Stroke(
            rect: rect,
            topLeft: radius(.left, .top, dx: leftGap, dy: topGap),
            topRight: radius(.right, .top, dx: rightGap, dy: topGap),
            bottomRight: radius(.right, .bottom, dx: rightGap, dy: bottomGap),
            bottomLeft: radius(.left, .bottom, dx: leftGap, dy: bottomGap)
        )
    }
}

/// The radius of the screen's rounded corners, in points. UIKit has no public API for it, and the private
/// `_displayCornerRadius` would not pass App Review, so this keeps a table of the published values by the
/// screen's portrait size and scale. An unknown iPhone with a home indicator gets the smallest radius of any
/// rounded iPhone, which keeps the outline inside its display; an iPad with one gets the iPad's; a screen
/// without one has square corners.
enum DisplayCornerRadius {
    static func points(portraitSize size: CGSize, scale: CGFloat, isPad: Bool, hasHomeIndicator: Bool) -> CGFloat {
        guard hasHomeIndicator else { return 0 }
        if isPad { return 18 }
        let width = min(size.width, size.height), height = max(size.width, size.height)
        switch (width, height) {
        case (375, 812): return 39 // X, XS, 11 Pro; the 12 and 13 mini (44) share the size, so take the smaller
        case (414, 896): return scale < 3 ? 41.5 : 39 // XR and 11; XS Max and 11 Pro Max
        case (390, 844): return 47.33 // 12, 12 Pro, 13, 13 Pro, 14, 16e
        case (428, 926): return 53.33 // 12 Pro Max, 13 Pro Max, 14 Plus
        case (393, 852), (430, 932): return 55 // 14 Pro to 16, 14 Pro Max to 16 Plus
        case (402, 874), (440, 956): return 62 // 16 Pro, 17, 17 Pro; 16 Pro Max, 17 Pro Max
        default: return 39
        }
    }
}

/// One internal tmux pane boundary expressed in window-grid coordinates.
///
/// `firstPaneID` is the pane on the left of a vertical separator or above a
/// horizontal separator. `secondPaneID` is the pane on the other side. The
/// separator is presentation-only: it never changes either pane's grid rect.
struct GhosttyPaneSeparatorSegment: Equatable, Sendable {
    let orientation: GhosttyPaneLine.Orientation
    let position: CGFloat
    let start: CGFloat
    let end: CGFloat
    let firstPaneID: UUID
    let secondPaneID: UUID

    func focusedRange(focusedPaneID: UUID?, paneCount: Int) -> Range<CGFloat>? {
        guard let focusedPaneID,
              focusedPaneID == firstPaneID || focusedPaneID == secondPaneID,
              start < end
        else { return nil }

        guard paneCount == 2 else { return start..<end }

        let midpoint = start + (end - start) / 2
        return focusedPaneID == firstPaneID
            ? start..<midpoint
            : midpoint..<end
    }
}

/// tmux's pane dividers: one line in the middle of each 1-cell border between two panes, and over it
/// a thicker accent line along the focused pane's side.
enum GhosttyPaneSeparatorLayout {
    struct Pane: Equatable, Sendable {
        let id: UUID
        let frame: GhosttyTerminalGridRect
    }

    static let separatorWidth: CGFloat = 1
    static let focusedSeparatorWidth: CGFloat = 2

    /// The lines for the panes shown in a window: every separator, then the focused pane's accents. With
    /// `outlinesFocusedPane`, a split window has only the separators: the focused pane is boxed by its
    /// `outline(for:)` instead.
    static func lines(
        for panes: [GhosttyTerminalViewportPresentationProjection.Pane],
        outlinesFocusedPane: Bool = false
    ) -> [GhosttyPaneLine] {
        let visible = panes.compactMap { pane in
            pane.visibleFrame.map { Pane(id: pane.id, frame: $0) }
        }
        let separators = segments(for: visible)
        let separatorLines = separators.map {
            line($0, from: $0.start, to: $0.end, ink: .separator, width: separatorWidth)
        }
        if outlinesFocusedPane, outline(for: panes) != nil {
            return separatorLines
        }
        let focusedPaneID = panes.first { $0.visibleFrame != nil && $0.isFocused }?.id
        let focused = separators.compactMap { separator in
            separator.focusedRange(focusedPaneID: focusedPaneID, paneCount: visible.count).map {
                line(separator, from: $0.lowerBound, to: $0.upperBound, ink: .focus, width: focusedSeparatorWidth)
            }
        }
        return separatorLines + focused
    }

    /// The box around the focused pane of a split window, or nil when nothing is split or no pane shown is
    /// focused. An inner side lies on the middle of tmux's border cell; a side on the window's border is
    /// marked so the screen can run it out to the screen's edge.
    static func outline(for panes: [GhosttyTerminalViewportPresentationProjection.Pane]) -> GhosttyPaneOutline? {
        let visible = panes.compactMap { pane in
            pane.visibleFrame.map { Pane(id: pane.id, frame: $0) }
        }
        guard !segments(for: visible).isEmpty,
              let focusedID = panes.first(where: { $0.visibleFrame != nil && $0.isFocused })?.id,
              let pane = visible.first(where: { $0.id == focusedID })
        else { return nil }
        let windowColumns = visible.map { CGFloat($0.frame.x) + CGFloat($0.frame.columns) }.max() ?? 0
        let windowRows = visible.map { CGFloat($0.frame.y) + CGFloat($0.frame.rows) }.max() ?? 0
        let x = CGFloat(pane.frame.x), y = CGFloat(pane.frame.y)
        let maxX = x + CGFloat(pane.frame.columns), maxY = y + CGFloat(pane.frame.rows)
        var edges: GhosttyPaneOutline.Edges = []
        if x <= 0 { edges.insert(.left) }
        if y <= 0 { edges.insert(.top) }
        if maxX >= windowColumns { edges.insert(.right) }
        if maxY >= windowRows { edges.insert(.bottom) }
        return GhosttyPaneOutline(
            left: x <= 0 ? 0 : x - 0.5,
            top: y <= 0 ? 0 : y - 0.5,
            right: maxX >= windowColumns ? windowColumns : maxX + 0.5,
            bottom: maxY >= windowRows ? windowRows : maxY + 0.5,
            windowEdges: edges
        )
    }

    private static func line(
        _ separator: GhosttyPaneSeparatorSegment,
        from start: CGFloat,
        to end: CGFloat,
        ink: GhosttyPaneLine.Ink,
        width: CGFloat
    ) -> GhosttyPaneLine {
        GhosttyPaneLine(
            orientation: separator.orientation,
            position: separator.position,
            start: start,
            end: end,
            ink: ink,
            width: width,
            cap: .butt
        )
    }

    static func segments(for panes: [Pane]) -> [GhosttyPaneSeparatorSegment] {
        guard panes.count > 1 else { return [] }

        var result: [GhosttyPaneSeparatorSegment] = []
        for firstIndex in panes.indices {
            for secondIndex in panes.index(after: firstIndex)..<panes.endIndex {
                if let segment = segment(
                    between: panes[firstIndex],
                    and: panes[secondIndex]
                ) {
                    result.append(segment)
                }
            }
        }
        return result
    }

    private static func segment(
        between first: Pane,
        and second: Pane
    ) -> GhosttyPaneSeparatorSegment? {
        let firstRight = Int64(first.frame.x) + Int64(first.frame.columns)
        let secondRight = Int64(second.frame.x) + Int64(second.frame.columns)
        if firstRight + 1 == Int64(second.frame.x)
            || secondRight + 1 == Int64(first.frame.x)
        {
            let firstIsLeft = firstRight < secondRight
            let left = firstIsLeft ? first : second
            let right = firstIsLeft ? second : first
            return makeSegment(
                orientation: .vertical,
                first: left,
                second: right,
                position: right.frame.x,
                firstSpan: (left.frame.y, left.frame.rows),
                secondSpan: (right.frame.y, right.frame.rows)
            )
        }

        let firstBottom = Int64(first.frame.y) + Int64(first.frame.rows)
        let secondBottom = Int64(second.frame.y) + Int64(second.frame.rows)
        if firstBottom + 1 == Int64(second.frame.y)
            || secondBottom + 1 == Int64(first.frame.y)
        {
            let firstIsTop = firstBottom < secondBottom
            let top = firstIsTop ? first : second
            let bottom = firstIsTop ? second : first
            return makeSegment(
                orientation: .horizontal,
                first: top,
                second: bottom,
                position: bottom.frame.y,
                firstSpan: (top.frame.x, top.frame.columns),
                secondSpan: (bottom.frame.x, bottom.frame.columns)
            )
        }

        return nil
    }

    private static func makeSegment(
        orientation: GhosttyPaneLine.Orientation,
        first: Pane,
        second: Pane,
        position: UInt32,
        firstSpan: (start: UInt32, length: UInt32),
        secondSpan: (start: UInt32, length: UInt32)
    ) -> GhosttyPaneSeparatorSegment? {
        let start = max(Int64(firstSpan.start), Int64(secondSpan.start))
        let end = min(
            Int64(firstSpan.start) + Int64(firstSpan.length),
            Int64(secondSpan.start) + Int64(secondSpan.length)
        )
        guard start < end else { return nil }

        return GhosttyPaneSeparatorSegment(
            orientation: orientation,
            position: CGFloat(position) - 0.5,
            start: CGFloat(start) - 0.5,
            end: CGFloat(end) + 0.5,
            firstPaneID: first.id,
            secondPaneID: second.id
        )
    }
}

struct GhosttyCompositeViewportLayout: Equatable {
    let origin: CGPoint
    let canvasSize: CGSize
    let cellSize: CGSize
    /// How much the panes shrink so the canvas fits the viewport's width, when tmux's window is wider than this
    /// client (another, wider client owns its size); 1 otherwise. Panes keep their size and draw at this scale.
    let fitScale: CGFloat
    /// The viewport's width, in points, which the pan range is measured against.
    private let boundsWidth: CGFloat

    /// How far the canvas can pan left, in screen points (after `fitScale`) before its right edge meets the
    /// viewport's: 0 when the canvas is no wider than the viewport.
    var maxPanOffset: CGFloat { max(0, canvasSize.width * fitScale - boundsWidth) }

    /// `gridShift` moves the canvas down, under a row, so a row boundary meets the screen's bottom edge
    /// (`TerminalTopOverscan.gridShift`). `widthFactor` is how many viewport widths the canvas may fill before it
    /// is scaled down (the terminal width setting); below 1 it counts as 1. `panOffset` moves the canvas left by
    /// that many points, to show the part of a wide window past the screen; it isn't clamped here, the pan model
    /// keeps it within `maxPanOffset` but for a rubber band past either end. A non-finite pan counts as 0.
    init?(
        bounds: CGRect,
        grid: GhosttyTerminalGridSize,
        cellMetrics: GhosttyTerminalCellDisplayMetrics,
        gridShift: CGFloat = 0,
        widthFactor: CGFloat = 1,
        panOffset: CGFloat = 0
    ) {
        guard grid.columns > 0, grid.rows > 0,
              cellMetrics.pixelWidth > 0, cellMetrics.pixelHeight > 0,
              cellMetrics.contentScale.isFinite,
              cellMetrics.contentScale > 0
        else { return nil }
        let scale = CGFloat(cellMetrics.contentScale)
        cellSize = CGSize(
            width: CGFloat(cellMetrics.pixelWidth) / scale,
            height: CGFloat(cellMetrics.pixelHeight) / scale
        )
        canvasSize = CGSize(
            width: CGFloat(grid.columns) * cellSize.width,
            height: CGFloat(grid.rows) * cellSize.height
        )
        // The canvas is centred across but anchored to the top, moved down only by the grid's shift, which
        // the keyboard doesn't change. A grid that doesn't fill the viewport, as while a resize waits for the
        // server, must not move when the viewport changes: centring it shifted the content each time the
        // keyboard moved.
        let unsnappedOriginX = max((bounds.width - canvasSize.width) / 2, 0)
        let shift = gridShift.isFinite ? max(0, gridShift) : 0
        let pan = panOffset.isFinite ? panOffset : 0
        let originX = ((unsnappedOriginX - pan) * scale).rounded() / scale
        origin = CGPoint(x: originX, y: (shift * scale).rounded() / scale)
        // The width the canvas is fitted to: the chosen width, a multiple of the viewport's.
        let fitWidth = bounds.width * (widthFactor.isFinite ? max(widthFactor, 1) : 1)
        // Half a point of slack, so rounding never scales a grid that fits.
        fitScale = canvasSize.width > fitWidth + 0.5 && fitWidth > 0 ? fitWidth / canvasSize.width : 1
        boundsWidth = bounds.width
    }

    private init(origin: CGPoint, canvasSize: CGSize, cellSize: CGSize, boundsWidth: CGFloat) {
        self.origin = origin
        self.canvasSize = canvasSize
        self.cellSize = cellSize
        self.boundsWidth = boundsWidth
        fitScale = 1
    }

    /// The layout as the panes show on screen, at `fitScale`: the same origin, the canvas and cells scaled. What
    /// draws over the panes (their lines, outline, handles and the agent's highlights) is placed from it.
    var fitted: GhosttyCompositeViewportLayout {
        guard fitScale != 1 else { return self }
        return GhosttyCompositeViewportLayout(
            origin: origin,
            canvasSize: CGSize(width: canvasSize.width * fitScale, height: canvasSize.height * fitScale),
            cellSize: CGSize(width: cellSize.width * fitScale, height: cellSize.height * fitScale),
            boundsWidth: boundsWidth
        )
    }

    /// Where `frame`, in this layout's points, shows at `fitScale`: scaled about the canvas's origin.
    func fittedFrame(_ frame: CGRect) -> CGRect {
        guard fitScale != 1 else { return frame }
        return CGRect(
            x: origin.x + (frame.minX - origin.x) * fitScale,
            y: origin.y + (frame.minY - origin.y) * fitScale,
            width: frame.width * fitScale,
            height: frame.height * fitScale
        )
    }

    func frame(for gridRect: GhosttyTerminalGridRect) -> CGRect {
        CGRect(
            x: origin.x + CGFloat(gridRect.x) * cellSize.width,
            y: origin.y + CGFloat(gridRect.y) * cellSize.height,
            width: CGFloat(gridRect.columns) * cellSize.width,
            height: CGFloat(gridRect.rows) * cellSize.height
        )
    }
}

/// The authoritative tmux window grid projected into one VoiceMux viewport.
///
/// Pane rectangles remain expressed in tmux cells. UIKit converts them to
/// points only at the final layout boundary, so topology never depends on
/// device pixels or renderer state.
struct GhosttyTerminalViewportPresentationProjection: Equatable {
    struct Pane: Identifiable, Equatable, Sendable {
        let id: UUID
        let normalFrame: GhosttyTerminalGridRect
        let visibleFrame: GhosttyTerminalGridRect?
        let isFocused: Bool
        let currentCommand: String
        let currentPath: String
    }

    static let empty = GhosttyTerminalViewportPresentationProjection(
        windowGrid: nil,
        cellMetrics: nil,
        panes: [],
        paneLines: [],
        focusedSurfaceID: nil,
        isServerZoomed: false,
        windowCount: 0
    )

    let windowGrid: GhosttyTerminalGridSize?
    let cellMetrics: GhosttyTerminalCellDisplayMetrics?
    let panes: [Pane]
    /// Drawn in order over the space between and around the panes.
    let paneLines: [GhosttyPaneLine]
    /// The focused pane's box, drawn over the panes (`GhosttyPaneSeparatorLayout.outline(for:)`).
    var paneOutline: GhosttyPaneOutline? = nil
    let focusedSurfaceID: UUID?
    let isServerZoomed: Bool
    let windowCount: Int
    /// The borders between the panes shown, where the overview's resize handles sit. Empty when nothing
    /// is split.
    var paneSeparators: [GhosttyPaneSeparatorSegment] = []

    /// A split window shown whole, each pane in its own frame: not zoomed, more than one pane visible.
    var isOverview: Bool {
        !isServerZoomed && panes.lazy.filter { $0.visibleFrame != nil }.count > 1
    }

    /// A swipe switches windows when there is more than one.
    var canNavigateWindows: Bool {
        windowCount > 1
    }
}

enum GhosttyTopologyActionInteractionEffect: Equatable, Sendable {
    case none
    case refocusOnly
    case refocusAndDismissOnQueued

    var requestsInputRefocus: Bool {
        switch self {
        case .none:
            false
        case .refocusOnly, .refocusAndDismissOnQueued:
            true
        }
    }

    var dismissesSelectionSheetOnQueued: Bool {
        self == .refocusAndDismissOnQueued
    }
}

struct GhosttyWindowSheetPresentationProjection: Equatable, Sendable {
    let previewLeafIDs: [UUID]
}

struct GhosttyPaneSheetPresentationProjection: Equatable, Sendable {
    let topLevelID: UUID
}

struct GhosttyPaneSelectionSheetTopologyProjection: Equatable, Sendable {
    let topLevelID: UUID?
    let shouldDismissPaneSheet: Bool
}

/// A rename field supplied by the backend: its current name and automatic-name placeholder.
struct TerminalRenameField: Equatable, Sendable {
    let name: String
    let placeholder: String

    /// `text` as the rename alert saves it: without the spaces and newlines at its ends.
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the alert can save `text`: once trimmed, a name tmux takes as one line (not empty, no newline or other
    /// control character), so Save stays off rather than sending one tmux would refuse.
    static func accepts(_ text: String) -> Bool {
        TmuxSessionController.isValidWindowName(trimmed(text))
    }
}

/// What a close asks the user first, in its backend's words, as the selection sheets' dialog shows it.
struct GhosttyCloseConfirmation: Equatable, Sendable {
    let title: String
    let message: String
    /// The destructive button's title.
    let action: String
}

struct GhosttyWindowSelectionSheetRenderProjection: Equatable, Sendable {
    struct Window: Identifiable, Equatable, Sendable {
        let id: UUID
        let displayName: String
        let displayIndex: Int
        let totalCount: Int
        let paneCount: Int
        let isSelected: Bool
        let focusedPreviewPaneID: UUID?
        /// What closing the window asks the user first; nil when it closes at once.
        var closeConfirmation: GhosttyCloseConfirmation?
        /// Nil when this backend does not offer Rename.
        var renameField: TerminalRenameField? = nil
        /// The window's number in tmux; nil until the server has said.
        var tmuxIndex: Int? = nil
    }

    let windows: [Window]
    let selectedWindowID: UUID?
    let previewLeafIDs: [UUID]
}

struct GhosttyPaneSelectionSheetRenderProjection: Equatable, Sendable {
    struct Pane: Identifiable, Equatable, Sendable {
        let id: UUID
        let frame: GhosttyTerminalGridRect?
        let currentCommand: String
        let currentPath: String
        /// What closing the pane asks the user first; nil when it closes at once.
        var closeConfirmation: GhosttyCloseConfirmation?
        /// Nil when this backend does not offer Rename.
        var renameField: TerminalRenameField? = nil
        /// The pane's own name in its backend, tmux's `#{pane_title}`; nil until known.
        var title: String? = nil
        /// The coding agent's state in the pane, when one runs there; nil otherwise or until known.
        var agentState: TerminalPaneAgentState? = nil
        /// The pane's number in its tmux window; nil until the server has said.
        var tmuxIndex: Int? = nil
    }

    let panes: [Pane]
    let selectedPaneID: UUID?
    let isServerZoomed: Bool

    var paneCount: Int { panes.count }
}

@MainActor
enum GhosttyTerminalPresentationProjector {
    static func terminalScreenPresentationProjection(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool,
        commandFailureMessage: String?,
        noticeMessage: String? = nil,
        debugStatus: String,
        registryDebugSummary: String,
        presentedSurfaceID: UUID?,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot,
        viewportProjection: GhosttyTerminalViewportPresentationProjection,
        selectedPanePresentation: TerminalPanePresentation = .pending,
        isShown: Bool = true,
        sessionHasDrawn: Bool = false,
        switchingTo switchingTab: String? = nil
    ) -> GhosttyTerminalScreenPresentationProjection {
        let readiness = TerminalReadinessProjector.snapshot(
            phase: phase,
            transportWritable: transportWritable,
            topLevelCount: snapshot.topLevels.count,
            selectedActiveLeafID: presentedSurfaceID,
            selectedPanePresentation: selectedPanePresentation,
            isShown: isShown,
            sessionHasDrawn: sessionHasDrawn
        )

        return GhosttyTerminalScreenPresentationProjection(
            readiness: readiness,
            interaction: terminalInteractionProjection(
                phase: phase,
                presentedSurfaceID: presentedSurfaceID,
                snapshot: snapshot,
                selectedPanePresentation: selectedPanePresentation
            ),
            viewport: viewportProjection,
            statusOverlay: terminalStatusOverlayProjection(
                readiness: readiness,
                commandFailureMessage: commandFailureMessage,
                noticeMessage: noticeMessage,
                switchingTo: switchingTab,
                debugStatus: debugStatus,
                registryDebugSummary: registryDebugSummary
            )
        )
    }

    /// A session's notice holds one message at a time, so at most one of a failure and a notice is given. A
    /// switch to another tab under way says so over everything but a failure. A session reconnecting, from any
    /// source, that has a screen to keep (`hasPriorFrame`) says it is reconnecting instead of opening, until the
    /// new screen draws.
    static func terminalStatusOverlayProjection(
        readiness: TerminalReadinessSnapshot,
        commandFailureMessage: String?,
        noticeMessage: String? = nil,
        switchingTo switchingTab: String? = nil,
        debugStatus: String,
        registryDebugSummary: String,
        sessionRuntimeState: TerminalRuntimeState? = nil,
        hasPriorFrame: Bool = false
    ) -> GhosttyTerminalStatusOverlayProjection {
        reconnectingStatusOverlay(
            baseTerminalStatusOverlayProjection(
                readiness: readiness,
                commandFailureMessage: commandFailureMessage,
                noticeMessage: noticeMessage,
                switchingTo: switchingTab,
                debugStatus: debugStatus,
                registryDebugSummary: registryDebugSummary
            ),
            sessionRuntimeState: sessionRuntimeState,
            hasPriorFrame: hasPriorFrame
        )
    }

    /// The screen's own status, with a reconnect laid over the states that only say the session is opening.
    static func reconnectingStatusOverlay(
        _ overlay: GhosttyTerminalStatusOverlayProjection,
        sessionRuntimeState: TerminalRuntimeState?,
        hasPriorFrame: Bool,
        isAwaitingAnchor: Bool = false
    ) -> GhosttyTerminalStatusOverlayProjection {
        // The last screen is kept until the new screen draws, which can be after the session reports connected,
        // and after that until its panes are back at the lines they were scrolled to (`isAwaitingAnchor`).
        // A session that settled failed shows its own status.
        guard hasPriorFrame, let sessionRuntimeState, sessionRuntimeState.disconnectedReason == nil else {
            return overlay
        }
        if isAwaitingAnchor, overlay == .ready { return .reconnecting }
        switch overlay {
        case .starting, .waitingForPanes:
            return .reconnecting
        default:
            return overlay
        }
    }

    private static func baseTerminalStatusOverlayProjection(
        readiness: TerminalReadinessSnapshot,
        commandFailureMessage: String?,
        noticeMessage: String?,
        switchingTo switchingTab: String?,
        debugStatus: String,
        registryDebugSummary: String
    ) -> GhosttyTerminalStatusOverlayProjection {
        switch readiness.phase {
        case .idle, .starting:
            return .starting
        case .failed(let message, let reason):
            return .failed(message: message, reason: reason)
        case .running:
            if case .failed(let reason) = readiness.selectedPanePresentation {
                return .failed(message: reason.message, reason: reason)
            }
            if let commandFailureMessage {
                return .commandFailure(commandFailureMessage)
            }
            if let switchingTab {
                return .switching(switchingTab)
            }
            if let noticeMessage {
                return .notice(noticeMessage)
            }
            if TerminalReadinessProjector.isTerminalStatusReady(
                readiness,
                commandFailureMessage: nil
            ) {
                return .ready
            }
            if readiness.sessionHasDrawn, readiness.topLevelCount > 0, readiness.transportWritable,
               readiness.selectedPanePresentation == .pending || readiness.selectedPanePresentation == .awaitingFrame {
                return .awaitingPaneFrame
            }
            return .waitingForPanes(
                debugStatus: debugStatus,
                registryDebugSummary: registryDebugSummary
            )
        }
    }

    static func terminalInteractionProjection(
        phase: GhosttyTerminalRuntimePhase,
        presentedSurfaceID: UUID?,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot,
        selectedPanePresentation: TerminalPanePresentation = .pending
    ) -> GhosttyTerminalInteractionProjection {
        let selectedTopLevel = snapshot.selectedTopLevel
        let hasFocusedSurface = presentedSurfaceID != nil

        return GhosttyTerminalInteractionProjection(
            isInputAvailable: TerminalReadinessProjector.isInputAvailable(
                phase: phase,
                hasFocusedSurface: hasFocusedSurface && selectedPanePresentation == .ready
            ),
            hasFocusedSurface: hasFocusedSurface,
            selectedActiveLeafID: presentedSurfaceID,
            selectedWindowIndex: snapshot.selectedTopLevelIndex,
            windowCount: snapshot.topLevels.count,
            paneCount: selectedTopLevel?.leafIDs.count ?? 0,
            isWaitingForPanes: TerminalReadinessProjector.isWaitingForPanes(
                phase: phase,
                topLevelCount: snapshot.topLevels.count
            )
        )
    }

    static func createTopLevelInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        .refocusAndDismissOnQueued
    }

    static func splitFocusedPaneInteractionEffect() -> GhosttyTopologyActionInteractionEffect {
        .refocusAndDismissOnQueued
    }

    /// The menu's Split on a window: it selects that window and splits it, so the terminal takes the keyboard back
    /// on it, as after a split of the pane on screen. Nothing for a window the screen doesn't have.
    static func splitTopLevelInteractionEffect(
        _ id: UUID,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyTopologyActionInteractionEffect {
        snapshot.topLevels.contains(where: { $0.id == id }) ? .refocusAndDismissOnQueued : .none
    }

    static func closeTopLevelInteractionEffect(
        _ id: UUID,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyTopologyActionInteractionEffect {
        guard snapshot.topLevels.contains(where: { $0.id == id }) else {
            return .none
        }

        return snapshot.topLevels.count <= 1 ? .refocusAndDismissOnQueued : .none
    }

    static func closePaneInteractionEffect(
        _ id: UUID,
        inTopLevel topLevelID: UUID,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyTopologyActionInteractionEffect {
        guard
            let topLevel = snapshot.topLevels.first(where: { $0.id == topLevelID }),
            topLevel.leafIDs.contains(id)
        else {
            return .none
        }

        return topLevel.leafIDs.count == 1 ? .refocusOnly : .none
    }

    static func windowSheetPresentationProjection(
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyWindowSheetPresentationProjection? {
        guard !snapshot.topLevels.isEmpty else { return nil }

        return GhosttyWindowSheetPresentationProjection(
            previewLeafIDs: prioritizedWindowPreviewLeafIDs(snapshot: snapshot)
        )
    }

    static func selectedPaneSheetPresentationProjection(
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyPaneSheetPresentationProjection? {
        guard let topLevel = snapshot.selectedTopLevel else { return nil }

        return GhosttyPaneSheetPresentationProjection(topLevelID: topLevel.id)
    }

    static func paneCount(
        topLevelID: UUID,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> Int {
        snapshot.topLevels.first(where: { $0.id == topLevelID })?.leafIDs.count ?? 0
    }

    static func paneSelectionSheetTopologyProjection(
        topLevelID: UUID?,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyPaneSelectionSheetTopologyProjection {
        guard let topLevelID else {
            return GhosttyPaneSelectionSheetTopologyProjection(
                topLevelID: nil,
                shouldDismissPaneSheet: false
            )
        }

        let topLevelIsSelected = snapshot.selectedTopLevelID == topLevelID
        return GhosttyPaneSelectionSheetTopologyProjection(
            topLevelID: topLevelID,
            shouldDismissPaneSheet: !topLevelIsSelected
        )
    }

    static func windowSelectionSheetRenderProjection(
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> GhosttyWindowSelectionSheetRenderProjection {
        let topLevels = snapshot.topLevels
        let selectedWindowID = snapshot.selectedTopLevel?.id
        let totalCount = topLevels.count
        let windows = topLevels.enumerated().map { index, topLevel in
            GhosttyWindowSelectionSheetRenderProjection.Window(
                id: topLevel.id,
                displayName: displaySafeWindowName(topLevel.name),
                displayIndex: index + 1,
                totalCount: totalCount,
                paneCount: topLevel.leafIDs.count,
                isSelected: topLevel.id == selectedWindowID,
                focusedPreviewPaneID: topLevel.resolvedFocusedLeafID
            )
        }

        return GhosttyWindowSelectionSheetRenderProjection(
            windows: windows,
            selectedWindowID: selectedWindowID,
            previewLeafIDs: prioritizedWindowPreviewLeafIDs(snapshot: snapshot)
        )
    }

    private static func prioritizedWindowPreviewLeafIDs(
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot
    ) -> [UUID] {
        let selectedTopLevelID = snapshot.selectedTopLevelID
        let selected = snapshot.selectedTopLevel?.resolvedFocusedLeafID
        let remaining = snapshot.topLevels.lazy
            .filter { $0.id != selectedTopLevelID }
            .compactMap(\.resolvedFocusedLeafID)
        return [selected].compactMap { $0 } + remaining
    }

    private static func displaySafeWindowName(_ name: String) -> String {
        name.unicodeScalars.reduce(into: "") { result, scalar in
            guard scalar.properties.generalCategory != .control else { return }
            result.unicodeScalars.append(scalar)
        }
    }

    static func paneSelectionSheetRenderProjection(
        topLevelID: UUID,
        snapshot: GhosttyRuntimeSurfaceTopologySnapshot,
        viewport: GhosttyTerminalViewportPresentationProjection? = nil
    ) -> GhosttyPaneSelectionSheetRenderProjection {
        guard let topLevel = snapshot.topLevels.first(where: { $0.id == topLevelID }) else {
            return GhosttyPaneSelectionSheetRenderProjection(
                panes: [],
                selectedPaneID: nil,
                isServerZoomed: false
            )
        }

        let selectedPaneID = viewport?.focusedSurfaceID.flatMap { focusedID in
            topLevel.leafIDs.contains(focusedID) ? focusedID : nil
        } ?? topLevel.resolvedFocusedLeafID
        let viewportPanesByID = Dictionary(
            uniqueKeysWithValues: (viewport?.panes ?? []).map { ($0.id, $0) }
        )
        let panes = topLevel.leafIDs.map { paneID in
            GhosttyPaneSelectionSheetRenderProjection.Pane(
                id: paneID,
                frame: viewportPanesByID[paneID]?.normalFrame,
                currentCommand: viewportPanesByID[paneID]?.currentCommand ?? "",
                currentPath: viewportPanesByID[paneID]?.currentPath ?? ""
            )
        }

        return GhosttyPaneSelectionSheetRenderProjection(
            panes: panes,
            selectedPaneID: selectedPaneID,
            isServerZoomed: viewport?.isServerZoomed ?? false
        )
    }
}
