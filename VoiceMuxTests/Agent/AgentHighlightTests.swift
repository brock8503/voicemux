import XCTest
@testable import VoiceMux

@MainActor final class AgentHighlightTests: XCTestCase {
    private static let work = AgentApprovalScope(server: "mac-mini", session: "work")

    private func request(_ id: String, target: AgentApprovalTarget?, scope: AgentApprovalScope? = work) -> AgentApprovalRequest {
        AgentApprovalRequest(
            id: id, toolName: "run_command", title: "Run command", detail: "make", target: target, scope: scope,
            isMCP: false, call: AgentToolCall(id: id, name: "run_command", arguments: Data("{}".utf8), expectsResponse: true)
        )
    }

    func testTheHighlightFollowsTheRequestUnderReview() {
        XCTAssertEqual(
            AgentHighlight.approvals(request: request("t1", target: .pane("%3")), shownScope: Self.work),
            [AgentHighlight(id: "approval:t1", target: .pane("%3"), style: .approval, label: "needs approval")]
        )
    }

    func testNoHighlightWithoutATarget() {
        XCTAssertEqual(AgentHighlight.approvals(request: nil, shownScope: Self.work), [])
        XCTAssertEqual(AgentHighlight.approvals(request: request("t1", target: nil), shownScope: Self.work), [])
    }

    func testNoHighlightInAnotherSession() {
        let pending = request("t1", target: .pane("%3"))
        let other = AgentApprovalScope(server: "mac-mini", session: "logs")
        XCTAssertEqual(AgentHighlight.approvals(request: pending, shownScope: other), [])
        XCTAssertEqual(AgentHighlight.approvals(request: pending, shownScope: nil), [])
    }

    func testAnUnscopedRequestHighlightsWhereverItsTargetIs() {
        let pending = request("t1", target: .pane("%3"), scope: nil)
        XCTAssertEqual(
            AgentHighlight.approvals(request: pending, shownScope: Self.work).map(\.id),
            ["approval:t1"]
        )
    }

    /// The highlight outlines panes with the frames the UIKit viewport gives them; this pins that layout for a
    /// grid split side by side.
    func testTheViewportLayoutPlacesTwoPanesSideBySide() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 700, height: 500),
            grid: GhosttyTerminalGridSize(columns: 80, rows: 24),
            cellMetrics: GhosttyTerminalCellDisplayMetrics(pixelWidth: 16, pixelHeight: 32, contentScale: 2)
        ))
        XCTAssertEqual(layout.origin, CGPoint(x: 30, y: 0), "centred across, anchored to the top")
        XCTAssertEqual(layout.canvasSize, CGSize(width: 640, height: 384))
        XCTAssertEqual(
            layout.frame(for: GhosttyTerminalGridRect(x: 0, y: 0, columns: 40, rows: 24)),
            CGRect(x: 30, y: 0, width: 320, height: 384)
        )
        XCTAssertEqual(
            layout.frame(for: GhosttyTerminalGridRect(x: 41, y: 0, columns: 39, rows: 24)),
            CGRect(x: 358, y: 0, width: 312, height: 384)
        )
    }

    /// On a terminal twice the screen's width, panned, the highlight outlines each pane where the panned viewport
    /// shows it: moved left by the pan, unscaled, and cut to the screen.
    func testTheHighlightFramesMoveWithTheWideTerminalsPan() throws {
        let left = UUID()
        let right = UUID()
        func pane(_ id: UUID, _ frame: GhosttyTerminalGridRect) -> GhosttyTerminalViewportPresentationProjection.Pane {
            .init(id: id, normalFrame: frame, visibleFrame: frame, isFocused: false, currentCommand: "", currentPath: "")
        }
        let projection = GhosttyTerminalViewportPresentationProjection(
            windowGrid: GhosttyTerminalGridSize(columns: 160, rows: 24),
            cellMetrics: GhosttyTerminalCellDisplayMetrics(pixelWidth: 16, pixelHeight: 32, contentScale: 2),
            panes: [
                pane(left, GhosttyTerminalGridRect(x: 0, y: 0, columns: 80, rows: 24)),
                pane(right, GhosttyTerminalGridRect(x: 81, y: 0, columns: 79, rows: 24)),
            ],
            paneLines: [],
            focusedSurfaceID: left,
            isServerZoomed: false,
            windowCount: 1
        )
        let size = CGSize(width: 700, height: 500)
        let panes = ["%1": left, "%2": right]
        // The rows' shift under the top bars depends on the screen; only the frames across are pinned here.
        func across(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height) }

        let panned = try AgentHighlightViewportAnchors.paneFrames(
            panes: panes, projection: projection, size: size,
            layout: XCTUnwrap(AgentHighlightViewportAnchors.layout(
                projection: projection, size: size, widthFactor: 2, panOffset: 300
            ))
        )
        XCTAssertEqual(panned.map(\.id), ["%1", "%2"])
        XCTAssertEqual(panned.map { across($0.rect) }, [
            CGRect(x: 0, y: 0, width: 340, height: 384),
            CGRect(x: 348, y: 0, width: 352, height: 384),
        ])

        let unpanned = try AgentHighlightViewportAnchors.paneFrames(
            panes: panes, projection: projection, size: size,
            layout: XCTUnwrap(AgentHighlightViewportAnchors.layout(
                projection: projection, size: size, widthFactor: 2, panOffset: 0
            ))
        )
        XCTAssertEqual(unpanned.map { across($0.rect) }, [
            CGRect(x: 0, y: 0, width: 640, height: 384),
            CGRect(x: 648, y: 0, width: 52, height: 384),
        ])
    }
}
