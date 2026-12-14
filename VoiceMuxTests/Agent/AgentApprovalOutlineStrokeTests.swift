import XCTest
@testable import VoiceMux

/// The approval outline takes the focused pane's box (`GhosttyPaneOutline`): the user asked on 2026-12-14 for it to
/// reach the edges "like our selected pane border does", where before it was a box inside the pane's rows.
final class AgentApprovalOutlineStrokeTests: XCTestCase {
    private let left = UUID()
    private let right = UUID()

    private func pane(
        _ id: UUID, _ frame: GhosttyTerminalGridRect, visible: Bool = true, focused: Bool = false
    ) -> GhosttyTerminalViewportPresentationProjection.Pane {
        .init(
            id: id, normalFrame: frame, visibleFrame: visible ? frame : nil, isFocused: focused,
            currentCommand: "", currentPath: ""
        )
    }

    private func projection(_ panes: [GhosttyTerminalViewportPresentationProjection.Pane], zoomed: Bool = false)
        -> GhosttyTerminalViewportPresentationProjection
    {
        GhosttyTerminalViewportPresentationProjection(
            windowGrid: GhosttyTerminalGridSize(columns: 80, rows: 24), cellMetrics: nil, panes: panes, paneLines: [],
            focusedSurfaceID: panes.first { $0.isFocused }?.id, isServerZoomed: zoomed, windowCount: 1
        )
    }

    private var split: GhosttyTerminalViewportPresentationProjection {
        projection([
            pane(left, .init(x: 0, y: 0, columns: 39, rows: 24)),
            pane(right, .init(x: 40, y: 0, columns: 40, rows: 24), focused: true)
        ])
    }

    /// The pane the agent asks about is boxed as the focus box would box it, though another pane has the focus.
    func testAnUnfocusedPaneInASplitIsBoxedAsTheFocusBoxWouldBoxIt() {
        XCTAssertEqual(
            AgentApprovalOutlineStroke.outline(for: left, projection: split),
            GhosttyPaneOutline(left: 0, top: 0, right: 39.5, bottom: 24, windowEdges: [.left, .top, .bottom])
        )
    }

    func testTheFocusedPaneTakesTheFocusBoxItself() {
        XCTAssertEqual(
            AgentApprovalOutlineStroke.outline(for: right, projection: split),
            GhosttyPaneSeparatorLayout.outline(for: split.panes)
        )
    }

    /// A zoomed pane, the only one shown, runs along the window's border all round, as does a whole-window ask.
    func testAZoomedPaneAndTheWholeWindowRunAlongEveryBorder() {
        let zoomed = projection([
            pane(left, .init(x: 0, y: 0, columns: 80, rows: 24), focused: true),
            pane(right, .init(x: 40, y: 0, columns: 40, rows: 24), visible: false)
        ], zoomed: true)
        let all = GhosttyPaneOutline(
            left: 0, top: 0, right: 80, bottom: 24, windowEdges: [.left, .top, .right, .bottom]
        )
        XCTAssertEqual(AgentApprovalOutlineStroke.outline(for: left, projection: zoomed), all)
        XCTAssertEqual(AgentApprovalOutlineStroke.outline(for: nil, projection: split), all)
    }

    func testAPaneHiddenBehindAZoomedOneIsNotBoxed() {
        let zoomed = projection([
            pane(left, .init(x: 0, y: 0, columns: 80, rows: 24), focused: true),
            pane(right, .init(x: 40, y: 0, columns: 40, rows: 24), visible: false)
        ], zoomed: true)
        XCTAssertNil(AgentApprovalOutlineStroke.outline(for: right, projection: zoomed))
    }
}
