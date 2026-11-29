import UIKit
import XCTest

@testable import VoiceMux

final class GhosttyPaneResizeHandlesTests: XCTestCase {
    private let top = UUID()
    private let bottom = UUID()
    private let cell = CGSize(width: 8, height: 16)

    private func pane(_ id: UUID, _ frame: GhosttyTerminalGridRect, focused: Bool = false)
        -> GhosttyTerminalViewportPresentationProjection.Pane
    {
        .init(id: id, normalFrame: frame, visibleFrame: frame, isFocused: focused, currentCommand: "", currentPath: "")
    }

    private var stacked: [GhosttyTerminalViewportPresentationProjection.Pane] {
        [
            pane(top, .init(x: 0, y: 0, columns: 80, rows: 11), focused: true),
            pane(bottom, .init(x: 0, y: 12, columns: 80, rows: 12)),
        ]
    }

    private func separators(_ panes: [GhosttyTerminalViewportPresentationProjection.Pane]) -> [GhosttyPaneSeparatorSegment] {
        GhosttyPaneSeparatorLayout.segments(for: panes.compactMap { pane in
            pane.visibleFrame.map { GhosttyPaneSeparatorLayout.Pane(id: pane.id, frame: $0) }
        })
    }

    func testHandlesSitOnEachSeparatorWithA44PointHitArea() throws {
        let handles = GhosttyPaneResizeHandleLayout.handles(
            for: separators(stacked), origin: CGPoint(x: 10, y: 20), cellSize: cell
        )
        let handle = try XCTUnwrap(handles.first)
        XCTAssertEqual(handles.count, 1)
        XCTAssertEqual(handle.separator.firstPaneID, top)
        XCTAssertEqual(handle.axis, .height)
        XCTAssertEqual(handle.hitFrame.height, GhosttyPaneResizeHandleLayout.hitSize)
        XCTAssertEqual(handle.hitFrame.height, 44)
        XCTAssertGreaterThan(handle.pillFrame.width, handle.pillFrame.height)
        XCTAssertEqual(handle.pillFrame.size, CGSize(width: 36, height: 5))
        // The separator is the middle of row 11, across the window's 80 columns.
        let center = CGPoint(x: 10 + 40 * 8, y: 20 + 11.5 * 16)
        XCTAssertEqual(handle.pillFrame.midX, center.x, accuracy: 0.001)
        XCTAssertEqual(handle.pillFrame.midY, center.y, accuracy: 0.001)
        XCTAssertEqual(handle.hitFrame.midX, center.x, accuracy: 0.001)
        XCTAssertEqual(handle.hitFrame.midY, center.y, accuracy: 0.001)
    }

    func testVerticalSeparatorGetsAVerticalPill() throws {
        let left = UUID(), right = UUID()
        let handles = GhosttyPaneResizeHandleLayout.handles(
            for: separators([
                pane(left, .init(x: 0, y: 0, columns: 40, rows: 24)),
                pane(right, .init(x: 41, y: 0, columns: 39, rows: 24)),
            ]),
            origin: .zero, cellSize: cell
        )
        let handle = try XCTUnwrap(handles.first)
        XCTAssertEqual(handle.axis, .width)
        XCTAssertEqual(handle.separator.firstPaneID, left)
        XCTAssertEqual(handle.pillFrame.size, CGSize(width: 5, height: 36))
        XCTAssertEqual(handle.hitFrame.width, 44)
        XCTAssertEqual(handle.pillFrame.midX, 40.5 * 8, accuracy: 0.001)
        XCTAssertEqual(handle.pillFrame.midY, 12 * 16, accuracy: 0.001)
    }

    private var vertical: GhosttyPaneSeparatorSegment {
        GhosttyPaneSeparatorSegment(
            orientation: .vertical, position: 40.5, start: -0.5, end: 24.5,
            firstPaneID: UUID(), secondPaneID: UUID()
        )
    }

    private let leftFrame = GhosttyTerminalGridRect(x: 0, y: 0, columns: 40, rows: 24)

    func testDragSnapsToWholeCells() {
        XCTAssertEqual(
            GhosttyPaneResizeHandleLayout.targetCells(
                for: vertical, firstPaneFrame: leftFrame, dragPoints: 2.6 * 8, cellSize: cell, windowExtent: 80
            ),
            43
        )
        XCTAssertEqual(
            GhosttyPaneResizeHandleLayout.targetCells(
                for: vertical, firstPaneFrame: leftFrame, dragPoints: -2.4 * 8, cellSize: cell, windowExtent: 80
            ),
            38
        )
    }

    func testResizeClampsToTheWindowAndSkipsANoOpDrag() {
        func target(_ points: CGFloat) -> UInt32? {
            GhosttyPaneResizeHandleLayout.targetCells(
                for: vertical, firstPaneFrame: leftFrame, dragPoints: points, cellSize: cell, windowExtent: 80
            )
        }
        XCTAssertEqual(target(10_000), 78, "no further than leaves the other pane one cell and the border")
        XCTAssertEqual(target(-10_000), 1, "never below one cell")
        XCTAssertNil(target(0.3 * 8), "under half a cell changes nothing")
        XCTAssertNil(target(0))
        XCTAssertNil(
            GhosttyPaneResizeHandleLayout.targetCells(
                for: vertical, firstPaneFrame: .init(x: 0, y: 0, columns: 1, rows: 2),
                dragPoints: 100, cellSize: cell, windowExtent: 2
            ),
            "a window too small to split leaves nothing to resize"
        )
    }

    func testNoHandlesWhenZoomedOrSinglePane() {
        func projection(_ panes: [GhosttyTerminalViewportPresentationProjection.Pane], zoomed: Bool)
            -> GhosttyTerminalViewportPresentationProjection
        {
            GhosttyTerminalViewportPresentationProjection(
                windowGrid: .init(columns: 80, rows: 24),
                cellMetrics: nil,
                panes: panes,
                paneLines: [],
                focusedSurfaceID: nil,
                isServerZoomed: zoomed,
                windowCount: 1,
                paneSeparators: separators(panes)
            )
        }
        XCTAssertEqual(
            GhosttyPaneResizeHandleLayout.handles(in: projection(stacked, zoomed: false), origin: .zero, cellSize: cell).count,
            1
        )
        XCTAssertTrue(
            GhosttyPaneResizeHandleLayout.handles(in: projection(stacked, zoomed: true), origin: .zero, cellSize: cell).isEmpty
        )
        XCTAssertTrue(
            GhosttyPaneResizeHandleLayout.handles(in: projection([stacked[0]], zoomed: false), origin: .zero, cellSize: cell).isEmpty
        )
    }
}
