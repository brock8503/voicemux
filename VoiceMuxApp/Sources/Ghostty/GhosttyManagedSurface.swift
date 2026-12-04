import Foundation
import GhosttyKit
import UIKit

enum GhosttyRuntimeSelectionDirection {
    case previous
    case next

    func advancedIndex(from index: Int, count: Int) -> Int {
        precondition(count > 0)
        return switch self {
        case .previous: (index - 1 + count) % count
        case .next: (index + 1) % count
        }
    }
}

func ghosttyDiagnosticShortID(_ id: UUID?) -> String {
    guard let id else { return "nil" }
    return String(id.uuidString.prefix(8))
}

func ghosttyDiagnosticPointer(_ pointer: UnsafeMutableRawPointer?) -> String {
    guard let pointer else { return "nil" }
    return String(format: "0x%llx", UInt64(UInt(bitPattern: pointer)))
}

func ghosttyDiagnosticRect(_ rect: CGRect) -> String {
    String(
        format: "%.1fx%.1f@%.1f,%.1f",
        rect.width,
        rect.height,
        rect.minX,
        rect.minY
    )
}

func ghosttyDiagnosticSurfaceSize(_ size: ghostty_surface_size_s) -> String {
    "\(size.columns)x\(size.rows) cells \(size.width_px)x\(size.height_px)px cell=\(size.cell_width_px)x\(size.cell_height_px)"
}

/// Pane input the composer awaits before sending what follows. The result
/// says whether the backend delivered the input.
@MainActor
protocol TerminalPaneInputSink: AnyObject {
    func sendPasteAwaitingCommandCompletion(_ text: String) async -> Bool
    func sendKeyEventAwaitingCommandCompletion(_ event: GhosttySurfaceKeyEvent) async -> Bool
}

/// Stable screen-facing projection of one pane renderer.
/// The renderer owns native lifetime and display updates; this type contains
/// only UIKit presentation state and direct terminal interaction forwarding.
@MainActor
final class GhosttyManagedSurface {
    let id: UUID
    let view: GhosttyKitSurfaceView
    private(set) var controlSurface: GhosttyKitControlSurface

    private weak var inputSink: (any TerminalPaneInputSink)?
    private(set) var isFocused = false
    private(set) var isVisible = false
    private(set) var rendererIsAvailable = true
    private(set) var rendererRecoverySnapshot: CGImage?
    private(set) var scrollState: GhosttySurfaceScrollState
    private(set) var scrollRoute: GhosttySurfaceScrollRoute
    /// Whether input went to the pane since its terminal last changed, so a move to the bottom since then
    /// is the user's.
    private var sentInputSinceTerminalChange = false
    var onScrollStateChange: (() -> Void)?
    /// For the pane viewport: the viewport is about to go to the bottom, so a scroll the user still has in
    /// flight has to stop first instead of carrying it back up.
    var onScrollToBottom: (() -> Void)?
    /// For the screen's scroll to bottom button, apart from the pane viewport that owns `onScrollStateChange`.
    var onScrollPositionChange: (() -> Void)?
    var onLocalSelectionGeometryChange: (() -> Void)?
    var onRendererRecoveryChange: (() -> Void)?

    init(
        id: UUID,
        view: GhosttyKitSurfaceView,
        controlSurface: GhosttyKitControlSurface,
        inputSink: any TerminalPaneInputSink,
        interactionState: GhosttySurfaceInteractionState
    ) {
        self.id = id
        self.view = view
        self.controlSurface = controlSurface
        self.inputSink = inputSink
        scrollState = interactionState.scrollState
        scrollRoute = interactionState.scrollRoute
    }

    func applyTerminalTheme(_ theme: TerminalTheme) {
        view.applyTerminalTheme(theme)
    }

    @discardableResult
    func sendInput(_ text: String) -> FocusedTerminalInputSubmissionResult {
        guard !text.isEmpty else { return .empty }
        guard rendererIsAvailable else { return .surfaceRejected }
        guard controlSurface.sendInput(text) else { return .surfaceRejected }
        sentInputSinceTerminalChange = true
        onLocalSelectionGeometryChange?()
        return .accepted
    }

    func sendPasteAwaitingCommandCompletion(_ text: String) async -> Bool {
        guard !text.isEmpty, rendererIsAvailable, let inputSink else { return false }
        sentInputSinceTerminalChange = true
        return await inputSink.sendPasteAwaitingCommandCompletion(text)
    }

    @discardableResult
    func sendKeyEvent(_ event: GhosttySurfaceKeyEvent) -> FocusedTerminalInputSubmissionResult {
        guard rendererIsAvailable else { return .surfaceRejected }
        guard controlSurface.sendKeyEvent(event) else { return .surfaceRejected }
        sentInputSinceTerminalChange = true
        onLocalSelectionGeometryChange?()
        return .accepted
    }

    func sendKeyEventAwaitingCommandCompletion(
        _ event: GhosttySurfaceKeyEvent
    ) async -> Bool {
        guard rendererIsAvailable, let inputSink else { return false }
        sentInputSinceTerminalChange = true
        let delivered = await inputSink.sendKeyEventAwaitingCommandCompletion(event)
        if delivered {
            onLocalSelectionGeometryChange?()
        }
        return delivered
    }

    /// Draws an input method's unfinished text over the cursor, nil to clear it. Like typing,
    /// composing ends the selection.
    func setPreedit(_ text: String?) {
        if text != nil { endSelection() }
        controlSurface.setPreedit(text)
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        _ = controlSurface.setVisible(visible)
    }

    func setFocused(_ focused: Bool) {
        guard focused != isFocused else { return }
        isFocused = focused
        _ = controlSurface.setFocused(focused)
    }

    func prepareForPermanentRemoval() {
        onScrollStateChange = nil
        onScrollToBottom = nil
        onScrollPositionChange = nil
        setFocused(false)
        setVisible(false)
        view.isHidden = true
        view.removeFromSuperview()
        onLocalSelectionGeometryChange?()
        onLocalSelectionGeometryChange = nil
        onRendererRecoveryChange = nil
    }

    func replaceControlSurface(_ replacement: GhosttyKitControlSurface) {
        controlSurface = replacement
        refreshInteractionState()
        isFocused = false
        isVisible = false
    }

    func beginRendererRecovery(snapshot: CGImage?) {
        rendererIsAvailable = false
        if let snapshot {
            rendererRecoverySnapshot = snapshot
        }
        onRendererRecoveryChange?()
    }

    func finishRendererReplacement(isAvailable: Bool) {
        rendererIsAvailable = isAvailable
        if isAvailable {
            rendererRecoverySnapshot = nil
        }
        onRendererRecoveryChange?()
    }

    /// Reads the scroll state after the pane's terminal changed. tmux rehydrating the pane (after a resize
    /// its terminal couldn't follow, say) erases and replays the history, which sends a viewport the user
    /// had scrolled up to the bottom; it opens again the same rows above the bottom. Input sent since the
    /// last change, or a scroll, which updates the state as it happens, leaves the new position alone.
    func terminalDidChange() {
        let before = scrollState
        let sentInput = sentInputSinceTerminalChange
        sentInputSinceTerminalChange = false
        refreshInteractionState()
        guard !sentInput, scrollRoute == .viewport,
              case .rowsAboveBottom = GhosttyKeptScrollPosition(before),
              GhosttyKeptScrollPosition(scrollState) == .bottom
        else { return }
        restore(GhosttyKeptScrollPosition(before))
    }

    func refreshInteractionState() {
        let state = controlSurface.interactionState()
        let changed = state.scrollState != scrollState || state.scrollRoute != scrollRoute
        scrollState = state.scrollState
        scrollRoute = state.scrollRoute
        if changed {
            onScrollStateChange?()
            onScrollPositionChange?()
        }
        onLocalSelectionGeometryChange?()
    }

    // MARK: Selection

    func selectWord(at point: CGPoint) -> GhosttyLocalSelectionOutcome {
        controlSurface.selectWord(at: point)
    }

    /// A link that doesn't match leaves the selection as it was.
    func selectLink(at point: CGPoint) -> GhosttyLocalLinkSelectionOutcome {
        controlSurface.selectLink(at: point)
    }

    /// The inline image under the point, in the view's points.
    func image(at point: CGPoint) -> GhosttyTerminalImage? {
        controlSurface.image(at: point)
    }

    func setSelectionEndpoint(
        _ endpoint: ghostty_terminal_surface_selection_endpoint_e,
        at point: CGPoint
    ) -> GhosttyLocalSelectionOutcome {
        controlSurface.setSelectionEndpoint(endpoint, at: point)
    }

    func clearSelection() -> GhosttyLocalSelectionOutcome {
        controlSurface.clearSelection()
    }

    /// Ends the selection for something other than the screen's own gestures, as input to the pane; the
    /// screen then lets its handles go.
    func endSelection() {
        guard Self.isActive(controlSurface.selectionSnapshot()) else { return }
        _ = clearSelection()
        onLocalSelectionGeometryChange?()
    }

    func selectionSnapshot() -> GhosttyLocalSelectionOutcome {
        controlSurface.selectionSnapshot()
    }

    private static func isActive(_ outcome: GhosttyLocalSelectionOutcome) -> Bool {
        if case .snapshot(let snapshot) = outcome { snapshot.isActive } else { false }
    }

    @discardableResult
    func sendMouseButton(_ event: GhosttySurfaceMouseButtonEvent) -> Bool {
        guard rendererIsAvailable else { return false }
        return controlSurface.sendMouseButton(event)
    }

    func sendMousePosition(
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods = []
    ) {
        guard rendererIsAvailable else { return }
        _ = controlSurface.sendMousePosition(position, mods: mods)
    }

    func sendMouseScroll(_ event: GhosttySurfaceMouseScrollEvent) {
        guard rendererIsAvailable else { return }
        _ = controlSurface.sendMouseScroll(event)
        refreshInteractionState()
    }

    @discardableResult
    func scrollToPosition(row: UInt64, cellOffset: Double) -> GhosttySurfaceScrollState {
        guard rendererIsAvailable else { return scrollState }
        let next = controlSurface.scrollToPosition(row: row, cellOffset: cellOffset)
        guard next != scrollState else { return scrollState }
        scrollState = next
        onScrollStateChange?()
        onScrollPositionChange?()
        onLocalSelectionGeometryChange?()
        return scrollState
    }

    /// Where this surface's viewport sits, as rows above the bottom, so another terminal of the same pane
    /// can open at the same place.
    var keptScrollPosition: GhosttyKeptScrollPosition {
        refreshInteractionState()
        return GhosttyKeptScrollPosition(scrollState)
    }

    /// Moves the viewport to `position`, counted up from this surface's bottom. A history shorter than that
    /// can't show the lines the user was reading, so it opens at the bottom, on live output. A pane whose
    /// scrolling doesn't move its viewport stays as it is.
    func restore(_ position: GhosttyKeptScrollPosition) {
        guard case .rowsAboveBottom(let rows, let cellOffset) = position else { return }
        refreshInteractionState()
        guard scrollRoute == .viewport else { return }
        let maxRow = scrollState.maxRow
        if rows > maxRow {
            scrollToPosition(row: maxRow, cellOffset: 0)
        } else {
            scrollToPosition(row: maxRow - rows, cellOffset: cellOffset)
        }
    }

    /// Where this surface's viewport sits, with the text of its top rows, for a reconnect's new terminal.
    var keptScrollAnchor: GhosttyKeptScrollAnchor {
        let position = keptScrollPosition
        guard case .rowsAboveBottom = position else { return .bottom }
        let rows = controlSurface.readViewportRows().map { Array($0.prefix(GhosttyKeptScrollAnchor.rowCount)) } ?? []
        return GhosttyKeptScrollAnchor(position: position, topRows: rows.map(Self.trimmingTrailingSpaces))
    }

    /// Moves the viewport to where `anchor`'s pane was: to the same rows above the bottom, then, when those
    /// rows aren't the anchor's, to where its rows are found again, nearest that place. Output printed while the
    /// connection was down moves the bottom, so the count alone would land too low. When the rows can't be found
    /// (rewrapped by a width change, or out of the history), the count stands.
    func restore(_ anchor: GhosttyKeptScrollAnchor) {
        guard case .rowsAboveBottom(_, let cellOffset) = anchor.position else { return }
        restore(anchor.position)
        guard scrollRoute == .viewport, anchor.isFindable else { return }
        let counted = scrollState.offset
        if let found = findRows(anchor.topRows, near: counted), found != counted {
            scrollToPosition(row: found, cellOffset: cellOffset)
        }
    }

    /// The row the block `rows` starts on, the match nearest `expected`, looked for a screen at a time outward
    /// from it. The surface is moved to look and put back; nil when the block isn't in the history.
    private func findRows(_ rows: [String], near expected: UInt64) -> UInt64? {
        let maxRow = scrollState.maxRow
        let screen = scrollState.len
        guard screen > UInt64(rows.count) else { return nil }
        // Screens overlap by the block's height less one, so a block across a screen's edge is still whole in one.
        let step = screen - UInt64(rows.count) + 1
        var starts = Array(stride(from: UInt64(0), through: maxRow, by: Int(step)))
        if starts.last != maxRow { starts.append(maxRow) }
        func distance(_ row: UInt64) -> UInt64 { row > expected ? row - expected : expected - row }
        starts.sort { distance($0) < distance($1) }
        var best: UInt64?
        defer { _ = controlSurface.scrollToPosition(row: expected, cellOffset: scrollState.cellOffset) }
        for start in starts.prefix(Self.maxScreensSearched) {
            if let best, distance(start) > distance(best) + screen { break }
            _ = controlSurface.scrollToPosition(row: start, cellOffset: 0)
            guard let shown = controlSurface.readViewportRows()?.map(Self.trimmingTrailingSpaces),
                  shown.count >= rows.count
            else { continue }
            for index in 0...(shown.count - rows.count) where Array(shown[index..<(index + rows.count)]) == rows {
                let row = start + UInt64(index)
                if best.map({ distance(row) < distance($0) }) ?? true { best = row }
            }
        }
        return best
    }

    #if DEBUG
    func readViewportRowsForTesting() -> [String]? {
        controlSurface.readViewportRows()?.map(Self.trimmingTrailingSpaces)
    }
    #endif

    /// How far the search for a kept pane's rows goes, in screens: past it the pane opens at the counted place.
    private static let maxScreensSearched = 200

    private static func trimmingTrailingSpaces(_ row: String) -> String {
        var row = Substring(row)
        while row.last == " " { row = row.dropLast() }
        return String(row)
    }

    /// Returns a pane whose scrolling moves its own viewport to its newest row.
    func scrollViewportToBottom() {
        refreshInteractionState()
        guard scrollRoute == .viewport else { return }
        // A scroll still in flight stops first, where it is, so its last offset can't move the viewport back up.
        onScrollToBottom?()
        scrollToPosition(row: scrollState.maxRow, cellOffset: 0)
    }

    func notifyLocalSelectionGeometryChanged() {
        onLocalSelectionGeometryChange?()
    }

    func isMouseCaptured() -> Bool {
        rendererIsAvailable && controlSurface.isMouseCaptured()
    }

    func diagnosticSummary() -> String {
        "surface=\(ghosttyDiagnosticShortID(id)) handle=\(String(describing: controlSurface.handle)) visible=\(isVisible) focused=\(isFocused) view=\(ghosttyDiagnosticRect(view.frame)) bounds=\(ghosttyDiagnosticRect(view.bounds)) size=\(ghosttyDiagnosticSurfaceSize(controlSurface.currentSize())) scroll=total:\(scrollState.total) offset:\(scrollState.offset) len:\(scrollState.len) route:\(scrollRoute)"
    }
}
