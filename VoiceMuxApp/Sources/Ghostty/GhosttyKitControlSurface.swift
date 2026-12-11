import CoreGraphics
import Foundation
import GhosttyKit

struct GhosttySurfaceDisplayMetrics: Equatable, Sendable {
    let contentScale: Double
    let pixelWidth: UInt32
    let pixelHeight: UInt32

    init(contentScale: Double, pixelWidth: UInt32, pixelHeight: UInt32) {
        self.contentScale = contentScale
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    init(size: CGSize, scale: CGFloat) {
        let rawScale = Double(scale)
        let safeScale = rawScale.isFinite && rawScale > 0 ? rawScale : 1
        contentScale = safeScale
        pixelWidth = Self.pixelDimension(points: size.width, scale: safeScale)
        pixelHeight = Self.pixelDimension(points: size.height, scale: safeScale)
    }

    private static func pixelDimension(points: CGFloat, scale: Double) -> UInt32 {
        let points = Double(points)
        guard points.isFinite, points > 0 else { return 1 }
        let pixels = (points * scale).rounded(.toNearestOrAwayFromZero)
        guard pixels.isFinite, pixels > 0 else { return 1 }
        return UInt32(min(pixels, Double(UInt32.max)))
    }
}

struct GhosttyTerminalCellDisplayMetrics: Equatable, Sendable {
    let pixelWidth: UInt32
    let pixelHeight: UInt32
    let contentScale: Double

    var pointWidth: CGFloat {
        CGFloat(Double(pixelWidth) / contentScale)
    }

    var pointHeight: CGFloat {
        CGFloat(Double(pixelHeight) / contentScale)
    }
}

struct GhosttyTerminalViewportMeasurement: Equatable, Sendable {
    let controlViewport: TmuxControlViewport
    let displayMetrics: GhosttySurfaceDisplayMetrics
    let cellMetrics: GhosttyTerminalCellDisplayMetrics

    init?(
        measuredSize: ghostty_surface_size_s,
        displayMetrics: GhosttySurfaceDisplayMetrics
    ) {
        guard let controlViewport = TmuxControlViewport(ghosttySurfaceSize: measuredSize),
              measuredSize.cell_width_px > 0,
              measuredSize.cell_height_px > 0
        else { return nil }
        self.controlViewport = controlViewport
        self.displayMetrics = displayMetrics
        cellMetrics = GhosttyTerminalCellDisplayMetrics(
            pixelWidth: measuredSize.cell_width_px,
            pixelHeight: measuredSize.cell_height_px,
            contentScale: displayMetrics.contentScale
        )
    }

    func displayMetrics(columns: UInt32, rows: UInt32) -> GhosttySurfaceDisplayMetrics? {
        let (pixelWidth, widthOverflow) = columns.multipliedReportingOverflow(
            by: cellMetrics.pixelWidth
        )
        let (pixelHeight, heightOverflow) = rows.multipliedReportingOverflow(
            by: cellMetrics.pixelHeight
        )
        guard columns > 0, rows > 0,
              !widthOverflow, !heightOverflow,
              pixelWidth > 0, pixelHeight > 0
        else { return nil }
        return GhosttySurfaceDisplayMetrics(
            contentScale: displayMetrics.contentScale,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }
}

struct GhosttySurfaceScrollState: Equatable {
    static let empty = GhosttySurfaceScrollState(total: 0, offset: 0, len: 0, cellOffset: 0)

    let total: UInt64
    let offset: UInt64
    let len: UInt64
    let cellOffset: Double

    init(total: UInt64, offset: UInt64, len: UInt64, cellOffset: Double) {
        self.total = total
        self.offset = offset
        self.len = len
        self.cellOffset = cellOffset
    }

    init(cValue: ghostty_terminal_surface_scrollbar_s) {
        self.init(
            total: cValue.total,
            offset: cValue.offset,
            len: cValue.len,
            cellOffset: cValue.cell_offset
        )
    }

    var maxRow: UInt64 {
        total > len ? total - len : 0
    }

    /// How many rows the viewport sits above the newest one.
    var rowsAboveBottom: UInt64 {
        maxRow > offset ? maxRow - offset : 0
    }
}

enum GhosttySurfaceScrollRoute: Equatable {
    case viewport
    case altScreenCursor
    case mouseReport

    init(cValue: ghostty_terminal_surface_scroll_route_e) {
        switch cValue {
        case GHOSTTY_TERMINAL_SURFACE_SCROLL_ROUTE_ALTERNATE_SCREEN_CURSOR:
            self = .altScreenCursor
        case GHOSTTY_TERMINAL_SURFACE_SCROLL_ROUTE_REMOTE_MOUSE:
            self = .mouseReport
        default:
            self = .viewport
        }
    }
}

struct GhosttySurfaceInteractionState: Equatable {
    static let empty = GhosttySurfaceInteractionState(
        scrollState: .empty,
        scrollRoute: .viewport,
        mouseCaptured: false
    )

    let scrollState: GhosttySurfaceScrollState
    let scrollRoute: GhosttySurfaceScrollRoute
    let mouseCaptured: Bool

    init(cValue: ghostty_terminal_surface_interaction_state_s) {
        scrollState = GhosttySurfaceScrollState(cValue: cValue.scrollbar)
        scrollRoute = GhosttySurfaceScrollRoute(cValue: cValue.route)
        mouseCaptured = cValue.mouse_captured
    }

    private init(
        scrollState: GhosttySurfaceScrollState,
        scrollRoute: GhosttySurfaceScrollRoute,
        mouseCaptured: Bool
    ) {
        self.scrollState = scrollState
        self.scrollRoute = scrollRoute
        self.mouseCaptured = mouseCaptured
    }
}

private func ghosttyTerminalCellFrame(
    _ value: ghostty_terminal_surface_cell_geometry_s,
    scaleFactor: Double
) -> CGRect? {
    guard value.visible else { return nil }
    return CGRect(
        x: CGFloat(value.x_px / scaleFactor),
        y: CGFloat(value.y_px / scaleFactor),
        width: CGFloat(Double(value.width_px) / scaleFactor),
        height: CGFloat(Double(value.height_px) / scaleFactor)
    )
}

struct GhosttyLocalSelectionSnapshot: Equatable {
    static let inactive = GhosttyLocalSelectionSnapshot(
        cValue: ghostty_terminal_surface_selection_snapshot_s(),
        scaleFactor: 1
    )
    /// A selection the screen shows no part of, as one scrolled off screen.
    static let offScreen = GhosttyLocalSelectionSnapshot(start: nil, end: nil, isActive: true)

    /// Each endpoint's cell, nil while it isn't on screen.
    let start: CGRect?
    let end: CGRect?
    let isActive: Bool

    init(cValue: ghostty_terminal_surface_selection_snapshot_s, scaleFactor: Double) {
        start = ghosttyTerminalCellFrame(cValue.start, scaleFactor: scaleFactor)
        end = ghosttyTerminalCellFrame(cValue.end, scaleFactor: scaleFactor)
        isActive = cValue.active
    }

    private init(start: CGRect?, end: CGRect?, isActive: Bool) {
        self.start = start
        self.end = end
        self.isActive = isActive
    }

    /// The same selection with the endpoints that aren't on screen hidden.
    func showing(start showsStart: Bool, end showsEnd: Bool) -> Self {
        Self(start: showsStart ? start : nil, end: showsEnd ? end : nil, isActive: isActive)
    }
}

/// A cell of a pane's text: its row, counted from the top of the viewport or of the pane's history, and
/// its column.
struct GhosttyTerminalCell: Hashable, Comparable, Sendable {
    let row: UInt64
    let column: UInt16

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

enum GhosttyLocalSelectionOutcome: Equatable {
    case snapshot(GhosttyLocalSelectionSnapshot)
    case unavailable
}

enum GhosttyLocalLinkSelectionOutcome: Equatable {
    case match(
        snapshot: GhosttyLocalSelectionSnapshot,
        explicitTarget: String?
    )
    case noMatch(snapshot: GhosttyLocalSelectionSnapshot)
    case unavailable
}

extension TmuxControlViewport {
    init?(ghosttySurfaceSize size: ghostty_surface_size_s) {
        guard size.columns > 0, size.rows > 0 else { return nil }
        self.init(
            columns: size.columns,
            rows: size.rows,
            pixelWidth: size.width_px,
            pixelHeight: size.height_px
        )
    }
}

/// MainActor wrapper over one terminal surface it does not own.
/// TerminalPaneRenderer and its backend fence own the native lifetime.
@MainActor
final class GhosttyKitControlSurface {
    enum Failure: Equatable {
        case native(ghostty_terminal_surface_result_e)
        case scaleChanged
    }

    let handle: ghostty_terminal_surface_t

    private let scaleFactor: Double
    private let onFailure: (Failure) -> Void
    private var invalidated = false
    private var failureReported = false
    private var missingImagesFailureLog = GhosttyMissingImagesFailureLog()

    init(
        surface: ghostty_terminal_surface_t,
        scaleFactor: Double,
        onFailure: @escaping (Failure) -> Void
    ) {
        handle = surface
        self.scaleFactor = scaleFactor
        self.onFailure = onFailure
    }

    var isInvalidated: Bool { invalidated }

    func invalidate() {
        invalidated = true
    }

    @discardableResult
    func sendInput(_ text: String) -> Bool {
        guard !invalidated else { return false }
        guard !text.isEmpty else { return true }
        return withUTF8(text) { pointer, count in
            Self.accepted(ghostty_terminal_surface_input(handle, pointer, count))
        }
    }

    @discardableResult
    func sendKeyEvent(_ event: GhosttySurfaceKeyEvent) -> Bool {
        guard !invalidated else { return false }
        return event.withCValue {
            Self.accepted(ghostty_terminal_surface_key(handle, $0))
        }
    }

    func keyTranslationMods(_ mods: GhosttySurfaceKeyEvent.Mods) -> GhosttySurfaceKeyEvent.Mods {
        guard !invalidated else { return mods }
        let filtered = ghostty_terminal_surface_key_translation_mods(
            handle,
            ghostty_input_mods_e(mods.rawValue)
        )
        return GhosttySurfaceKeyEvent.Mods(rawValue: UInt32(filtered.rawValue))
    }

    @discardableResult
    func sendMouseButton(_ event: GhosttySurfaceMouseButtonEvent) -> Bool {
        guard !invalidated else { return false }
        return event.withCValues {
            Self.accepted(ghostty_terminal_surface_mouse_button(handle, $0, $1, $2))
        }
    }

    @discardableResult
    func sendMousePosition(
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods = []
    ) -> Bool {
        guard !invalidated else { return false }
        return Self.accepted(ghostty_terminal_surface_mouse_pos(
            handle,
            Double(position.x) * scaleFactor,
            Double(position.y) * scaleFactor,
            ghostty_input_mods_e(mods.rawValue)
        ))
    }

    @discardableResult
    func sendMouseScroll(_ event: GhosttySurfaceMouseScrollEvent) -> Bool {
        guard !invalidated else { return false }
        return Self.accepted(ghostty_terminal_surface_mouse_scroll(
            handle,
            event.deltaX,
            event.deltaY,
            ghostty_input_scroll_mods_t(event.mods.rawValue)
        ))
    }

    func interactionState() -> GhosttySurfaceInteractionState {
        guard !invalidated else { return .empty }
        var state = ghostty_terminal_surface_interaction_state_s()
        let result = ghostty_terminal_surface_interaction_state(handle, &state)
        guard report(result) else { return .empty }
        return GhosttySurfaceInteractionState(cValue: state)
    }

    func scrollToPosition(row: UInt64, cellOffset: Double) -> GhosttySurfaceScrollState {
        guard !invalidated else { return .empty }
        var state = ghostty_terminal_surface_interaction_state_s()
        let result = ghostty_terminal_surface_scroll_to_position(
            handle,
            row,
            cellOffset,
            &state
        )
        _ = report(result)
        return GhosttySurfaceScrollState(cValue: state.scrollbar)
    }

    /// Sets the row the viewport stops at rather than follow its bottom past it, counted as the scroll state's offset
    /// counts, or clears it for nil (`ghostty_terminal_surface_set_follow_limit`): Ghostty applies it under the
    /// terminal's lock as its renderer takes a frame, once. True when a limit is set.
    @discardableResult
    func setFollowLimit(row: UInt64?) -> Bool {
        guard !invalidated else { return false }
        var set = false
        let result = ghostty_terminal_surface_set_follow_limit(handle, row != nil, row ?? 0, &set)
        guard report(result) else { return false }
        return set
    }

    func isMouseCaptured() -> Bool {
        interactionState().mouseCaptured
    }

    func selectionSnapshot() -> GhosttyLocalSelectionOutcome {
        guard !invalidated else { return .unavailable }
        var snapshot = ghostty_terminal_surface_selection_snapshot_s()
        let result = ghostty_terminal_surface_selection_snapshot(handle, &snapshot)
        return selectionOutcome(result, snapshot: snapshot, retryCommittedWake: false)
    }

    func cursorGeometry() -> CGRect? {
        guard !invalidated else { return nil }
        var geometry = ghostty_terminal_surface_cell_geometry_s()
        let result = ghostty_terminal_surface_cursor_geometry(handle, &geometry)
        guard report(result) else { return nil }
        return ghosttyTerminalCellFrame(geometry, scaleFactor: scaleFactor)
    }

    /// Draws an input method's unfinished text over the cursor; nil clears it. It is display
    /// only: nothing reaches the terminal.
    @discardableResult
    func setPreedit(_ text: String?) -> Bool {
        guard !invalidated else { return false }
        let value = text ?? ""
        let result = value.withCString {
            ghostty_terminal_surface_preedit(handle, $0, UInt(value.utf8.count))
        }
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_FAILED else { return report(result) }
        // The text was published before its wake failed; only the wake is retried.
        return report(ghostty_terminal_surface_terminal_changed(handle))
    }

    func selectWord(at point: CGPoint) -> GhosttyLocalSelectionOutcome {
        mutateSelection { snapshot in
            ghostty_terminal_surface_select_word(
                handle,
                Double(point.x) * scaleFactor,
                Double(point.y) * scaleFactor,
                snapshot
            )
        }
    }

    /// The boxes of cells holding the placeholders of kitty pictures that aren't stored (tmux kept the
    /// placeholders but the upload was lost), at most `limit` of them, in the view's rows (past the top overscan);
    /// nil when the surface can't say.
    func missingImages(limit: Int = 8) -> [GhosttyMissingImage]? {
        guard !invalidated else { return nil }
        var boxes = [ghostty_terminal_missing_image_s](repeating: ghostty_terminal_missing_image_s(), count: limit)
        var count = 0
        let result = ghostty_terminal_surface_missing_images(handle, &boxes, boxes.count, &count)
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
            missingImagesFailureLog.record(result)
            return nil
        }
        return boxes.prefix(min(count, limit)).map { GhosttyMissingImage($0, topOverscanRows: Int(topOverscanRows)) }
    }

    /// Copies the Kitty image placed under the point, in the view's points; nil on a miss.
    func image(at point: CGPoint) -> GhosttyTerminalImage? {
        guard !invalidated else { return nil }

        var matched = false
        var image = ghostty_terminal_image_s()
        let result = ghostty_terminal_surface_image_at(
            handle,
            Double(point.x) * scaleFactor,
            Double(point.y) * scaleFactor,
            &matched,
            &image
        )
        defer { ghostty_terminal_image_free(&image) }

        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK, matched, let rgba = image.rgba else { return nil }
        return GhosttyTerminalImage(
            width: Int(image.width),
            height: Int(image.height),
            rgba: Data(bytes: rgba, count: image.rgba_len)
        )
    }

    func selectLink(at point: CGPoint) -> GhosttyLocalLinkSelectionOutcome {
        guard !invalidated else { return .unavailable }

        var snapshotValue = ghostty_terminal_surface_selection_snapshot_s()
        var matched = false
        var target = ghostty_text_s()
        let result = ghostty_terminal_surface_select_link(
            handle,
            Double(point.x) * scaleFactor,
            Double(point.y) * scaleFactor,
            &snapshotValue,
            &matched,
            &target
        )
        defer {
            if target.text != nil {
                let freeResult = ghostty_terminal_surface_free_text(handle, &target)
                assert(freeResult == GHOSTTY_TERMINAL_SURFACE_INPUT_CONSUMED_NO_OUTPUT)
            }
        }

        let snapshot = GhosttyLocalSelectionSnapshot(
            cValue: snapshotValue,
            scaleFactor: scaleFactor
        )
        switch result {
        case GHOSTTY_TERMINAL_SURFACE_RESULT_OK where matched:
            let explicitTarget = target.text == nil
                ? nil
                : Self.decodeGhosttyText(target)
            return .match(snapshot: snapshot, explicitTarget: explicitTarget)
        case GHOSTTY_TERMINAL_SURFACE_RESULT_OK:
            return .noMatch(snapshot: snapshot)
        case GHOSTTY_TERMINAL_SURFACE_RESULT_INVALID_INPUT,
             GHOSTTY_TERMINAL_SURFACE_RESULT_OUT_OF_MEMORY:
            return .unavailable
        case GHOSTTY_TERMINAL_SURFACE_RESULT_FAILED:
            let retry = ghostty_terminal_surface_terminal_changed(handle)
            guard retry == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
                fail(.native(retry))
                return .unavailable
            }
            return .unavailable
        default:
            fail(.native(result))
            return .unavailable
        }
    }

    func setSelectionEndpoint(
        _ endpoint: ghostty_terminal_surface_selection_endpoint_e,
        at point: CGPoint
    ) -> GhosttyLocalSelectionOutcome {
        mutateSelection { snapshot in
            ghostty_terminal_surface_set_selection_endpoint(
                handle,
                endpoint,
                Double(point.x) * scaleFactor,
                Double(point.y) * scaleFactor,
                snapshot
            )
        }
    }

    /// Moves one endpoint to a cell of the viewport.
    func setSelectionEndpoint(
        _ endpoint: ghostty_terminal_surface_selection_endpoint_e,
        toViewportCell cell: GhosttyTerminalCell
    ) -> GhosttyLocalSelectionOutcome {
        guard let point = point(ofViewportCell: cell) else { return .unavailable }
        return setSelectionEndpoint(endpoint, at: point)
    }

    /// Selects the word at a cell of the viewport.
    func selectWord(atViewportCell cell: GhosttyTerminalCell) -> GhosttyLocalSelectionOutcome {
        guard let point = point(ofViewportCell: cell) else { return .unavailable }
        return selectWord(at: point)
    }

    /// The viewport cell at `frame`, the geometry a selection snapshot gives an endpoint.
    func viewportCell(of frame: CGRect) -> GhosttyTerminalCell? {
        guard let size = cellSize else { return nil }
        return viewportCell(at: CGPoint(x: frame.minX + size.width / 2, y: frame.minY + size.height / 2))
    }

    /// The viewport cell at `point`. The surface has no padding, so its cells start at its origin.
    func viewportCell(at point: CGPoint) -> GhosttyTerminalCell? {
        guard let size = cellSize else { return nil }
        let column = (point.x / size.width).rounded(.down)
        let row = (point.y / size.height).rounded(.down)
        guard column >= 0, row >= 0, column <= CGFloat(UInt16.max) else { return nil }
        return GhosttyTerminalCell(row: UInt64(row), column: UInt16(column))
    }

    /// The frame of `columns` of viewport row `row`, in points: the inverse of `viewportCell(of:)`.
    func viewportFrame(row: Int, columns: ClosedRange<Int>) -> CGRect? {
        guard let size = cellSize else { return nil }
        return CGRect(
            x: CGFloat(columns.lowerBound) * size.width,
            y: CGFloat(row) * size.height,
            width: CGFloat(columns.count) * size.width,
            height: size.height
        )
    }

    /// The middle of a cell of the viewport.
    private func point(ofViewportCell cell: GhosttyTerminalCell) -> CGPoint? {
        guard let size = cellSize else { return nil }
        return CGPoint(
            x: (CGFloat(cell.column) + 0.5) * size.width,
            y: (CGFloat(cell.row) + 0.5) * size.height
        )
    }

    /// The viewport's rows and columns.
    var viewportSize: (rows: UInt64, columns: UInt16) {
        let size = currentSize()
        return (UInt64(size.rows), size.columns)
    }

    /// One cell, in points.
    /// A cell's size in the view's points, once the surface has one.
    var viewportCellSize: CGSize? { cellSize }

    private var cellSize: CGSize? {
        let size = currentSize()
        guard size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
        return CGSize(
            width: CGFloat(Double(size.cell_width_px) / scaleFactor),
            height: CGFloat(Double(size.cell_height_px) / scaleFactor)
        )
    }

    func clearSelection() -> GhosttyLocalSelectionOutcome {
        mutateSelection { snapshot in
            ghostty_terminal_surface_clear_selection(handle, snapshot)
        }
    }

    func readSelection() -> String? {
        guard !invalidated else { return nil }
        var text = ghostty_text_s()
        let result = ghostty_terminal_surface_read_selection(handle, &text)
        guard result == GHOSTTY_TERMINAL_SURFACE_INPUT_SENT else { return nil }
        defer {
            let freeResult = ghostty_terminal_surface_free_text(handle, &text)
            assert(freeResult == GHOSTTY_TERMINAL_SURFACE_INPUT_CONSUMED_NO_OUTPUT)
        }
        return Self.decodeGhosttyText(text)
    }

    #if DEBUG
    /// The text of `count` rows of the screen from row `firstRow`, counted from the history's top as a scroll offset
    /// counts, one string per row; nil while a synchronized update has the rows half drawn, or past the kit's 512
    /// rows a read. For the scroll soak's probe.
    func readScreenRows(firstRow: UInt64, count: UInt32) -> [String]? {
        guard !invalidated else { return nil }
        var text = ghostty_text_s()
        let result = ghostty_terminal_surface_read_screen_rows(handle, firstRow, count, &text)
        guard result == GHOSTTY_TERMINAL_SURFACE_INPUT_SENT else { return nil }
        defer {
            let freeResult = ghostty_terminal_surface_free_text(handle, &text)
            assert(freeResult == GHOSTTY_TERMINAL_SURFACE_INPUT_CONSUMED_NO_OUTPUT)
        }
        return Self.decodeGhosttyText(text).components(separatedBy: "\n")
    }
    #endif

    /// The text of the viewport's rows, top first, one string per row; nil while a synchronized update has the
    /// rows half drawn.
    func readViewportRows() -> [String]? {
        guard !invalidated else { return nil }
        var text = ghostty_text_s()
        let result = ghostty_terminal_surface_read_viewport_rows(handle, &text)
        guard result == GHOSTTY_TERMINAL_SURFACE_INPUT_SENT else { return nil }
        defer {
            let freeResult = ghostty_terminal_surface_free_text(handle, &text)
            assert(freeResult == GHOSTTY_TERMINAL_SURFACE_INPUT_CONSUMED_NO_OUTPUT)
        }
        return Self.decodeGhosttyText(text).components(separatedBy: "\n")
    }

    @discardableResult
    func updateDisplay(metrics: GhosttySurfaceDisplayMetrics) -> Bool {
        guard !invalidated else { return false }
        guard metrics.contentScale == scaleFactor else {
            fail(.scaleChanged)
            return false
        }
        return report(ghostty_terminal_surface_set_size(
            handle,
            metrics.pixelWidth,
            metrics.pixelHeight
        ))
    }

    /// Rows Ghostty draws below the tmux grid, under the toolbar: blank at the bottom, history when scrolled.
    func setBottomOverscanRows(_ rows: UInt16) -> Bool {
        guard !invalidated else { return false }
        return report(ghostty_terminal_surface_set_bottom_overscan_rows(handle, rows))
    }

    /// Rows Ghostty draws above the tmux grid, under the top bars: history when there is any, blank otherwise.
    func setTopOverscanRows(_ rows: UInt16) -> Bool {
        guard !invalidated else { return false }
        guard report(ghostty_terminal_surface_set_top_overscan_rows(handle, rows)) else { return false }
        topOverscanRows = rows
        return true
    }

    /// The rows drawn above the tmux grid, as last set: the view's row 0 is the first of them, while GhosttyKit's
    /// viewport rows start at the grid.
    private(set) var topOverscanRows: UInt16 = 0

    @discardableResult
    func setFocused(_ focused: Bool) -> Bool {
        guard !invalidated else { return false }
        return report(ghostty_terminal_surface_set_focused(handle, focused))
    }

    @discardableResult
    func setVisible(_ visible: Bool) -> Bool {
        guard !invalidated else { return false }
        return report(ghostty_terminal_surface_set_visible(handle, visible))
    }

    @discardableResult
    func requestFrame() -> Bool {
        guard !invalidated else { return false }
        return report(ghostty_terminal_surface_request_frame(handle))
    }

    func currentSize() -> ghostty_surface_size_s {
        guard !invalidated else { return ghostty_surface_size_s() }
        var size = ghostty_surface_size_s()
        let result = ghostty_terminal_surface_size(handle, &size)
        guard report(result) else { return ghostty_surface_size_s() }
        return size
    }

    static func decodeGhosttyText(_ text: ghostty_text_s) -> String {
        guard let pointer = text.text, text.text_len > 0 else { return "" }
        return String(
            decoding: UnsafeRawBufferPointer(start: pointer, count: Int(text.text_len)),
            as: UTF8.self
        )
    }

    private func mutateSelection(
        _ operation: (UnsafeMutablePointer<ghostty_terminal_surface_selection_snapshot_s>)
            -> ghostty_terminal_surface_result_e
    ) -> GhosttyLocalSelectionOutcome {
        guard !invalidated else { return .unavailable }
        var snapshot = ghostty_terminal_surface_selection_snapshot_s()
        let result = operation(&snapshot)
        return selectionOutcome(result, snapshot: snapshot, retryCommittedWake: true)
    }

    private func selectionOutcome(
        _ result: ghostty_terminal_surface_result_e,
        snapshot value: ghostty_terminal_surface_selection_snapshot_s,
        retryCommittedWake: Bool
    ) -> GhosttyLocalSelectionOutcome {
        let snapshot = GhosttyLocalSelectionSnapshot(
            cValue: value,
            scaleFactor: scaleFactor
        )
        switch result {
        case GHOSTTY_TERMINAL_SURFACE_RESULT_OK,
             GHOSTTY_TERMINAL_SURFACE_RESULT_INVALID_INPUT:
            return .snapshot(snapshot)
        case GHOSTTY_TERMINAL_SURFACE_RESULT_OUT_OF_MEMORY:
            return .unavailable
        case GHOSTTY_TERMINAL_SURFACE_RESULT_FAILED where retryCommittedWake:
            let retry = ghostty_terminal_surface_terminal_changed(handle)
            guard retry == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
                fail(.native(retry))
                return .unavailable
            }
            return .snapshot(snapshot)
        default:
            fail(.native(result))
            return .unavailable
        }
    }

    private func withUTF8<Result>(
        _ text: String,
        body: (UnsafePointer<UInt8>?, Int) -> Result
    ) -> Result {
        if let result = text.utf8.withContiguousStorageIfAvailable({ buffer in
            body(buffer.baseAddress, buffer.count)
        }) {
            return result
        }
        return Array(text.utf8).withUnsafeBufferPointer {
            body($0.baseAddress, $0.count)
        }
    }

    @discardableResult
    private func report(_ result: ghostty_terminal_surface_result_e) -> Bool {
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
            fail(.native(result))
            return false
        }
        return true
    }

    private func fail(_ failure: Failure) {
        guard !failureReported else { return }
        failureReported = true
        invalidated = true
        onFailure(failure)
    }

    private static func accepted(_ result: ghostty_terminal_surface_input_result_e) -> Bool {
        result == GHOSTTY_TERMINAL_SURFACE_INPUT_SENT
            || result == GHOSTTY_TERMINAL_SURFACE_INPUT_CONSUMED_NO_OUTPUT
    }
}

/// The placeholder cells of a kitty picture whose upload never reached the terminal: tmux keeps a pane's
/// placeholder text but not its pictures, so a pane recaptured after a lost upload (tmux paused it) shows them
/// blank. Rows and columns are the viewport's.
struct GhosttyMissingImage: Equatable {
    let imageID: UInt32
    let row: Int
    let columns: Range<Int>
    let rowCount: Int
}

/// Logs the first time a surface can't list its missing pictures, with the terminal's result code alone: once per
/// surface, as the check runs after each redraw.
struct GhosttyMissingImagesFailureLog {
    private(set) var hasLogged = false

    mutating func record(_ result: ghostty_terminal_surface_result_e, logger: VoiceMuxLogger = .shared) {
        guard result != GHOSTTY_TERMINAL_SURFACE_RESULT_OK, !hasLogged else { return }
        hasLogged = true
        logger.log(.error, .terminal, "kittyImage.missingImagesFailed", ["result": Int(result.rawValue)])
    }
}

/// Which of the pictures a pane shows placeholders for to ask the phone's copy for, one check after another. A
/// picture asked for is not asked for again while it stays missing, unless it was put back and is missing again:
/// Ghostty drops a pane's output while it waits to recapture the pane (a resize as the pane hydrates), the copy put
/// back with it, and the recapture brings back only the placeholders. One put back `attemptLimit` times in a row and
/// missing each time is not asked for again.
struct GhosttyMissingImageRestores {
    struct Check: Equatable {
        /// The pictures to ask the phone's copy for.
        var restore: Set<UInt32> = []
        /// Those of `restore` that were put back and are missing again.
        var lost: Set<UInt32> = []
        /// Pictures put back `attemptLimit` times and missing still, which are not asked for again.
        var givenUp: Set<UInt32> = []
    }

    static let attemptLimit = 3

    /// What the last check found missing: asked for, or given up on.
    private var missing: Set<UInt32> = []
    /// Put back since the last check: missing at the next, they were lost.
    private var restored: Set<UInt32> = []
    /// Times each picture was asked for, since it was last seen shown.
    private var attempts: [UInt32: Int] = [:]

    /// A check found `ids` missing.
    mutating func check(missing ids: Set<UInt32>) -> Check {
        var check = Check()
        for id in restored {
            guard ids.contains(id) else {
                attempts[id] = nil
                continue
            }
            if attempts[id, default: 0] < Self.attemptLimit {
                check.lost.insert(id)
            } else {
                check.givenUp.insert(id)
            }
        }
        restored = []
        check.restore = ids.subtracting(missing).union(check.lost)
        for id in check.restore { attempts[id, default: 0] += 1 }
        missing = ids
        return check
    }

    /// The pictures `asked` for were put back, all but `unrestored` (the phone has no copy of those).
    mutating func restoreFinished(asked: Set<UInt32>, unrestored: Set<UInt32>) {
        restored.formUnion(asked.subtracting(unrestored))
    }
}

extension GhosttyMissingImage {
    /// From the terminal's box, whose rows count from the top of the screen it drew, below `topOverscanRows`.
    /// The box's numbers are 32-bit, so they are made Int before they are added.
    init(_ box: ghostty_terminal_missing_image_s, topOverscanRows: Int) {
        self.init(
            imageID: box.image_id,
            row: Int(box.row) + topOverscanRows,
            columns: Int(box.col)..<Int(box.col) + Int(box.cols),
            rowCount: Int(box.rows)
        )
    }
}
