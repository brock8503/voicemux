import GhosttyKit
import XCTest
@testable import VoiceMux

@MainActor
final class GhosttyTerminalPresentationProjectorTests: XCTestCase {
    func testTopologyAndSurfaceIdentityCannotDeclarePresentationSuccess() {
        let paneID = UUID()
        let failure = TerminalDisconnectReason(kind: .runtime, message: "first frame failed")
        for presentation in [TerminalPanePresentation.pending, .awaitingFrame, .failed(failure), .ready] {
            let snapshot = TerminalReadinessProjector.snapshot(
                phase: .running, transportWritable: true, topLevelCount: 1,
                selectedActiveLeafID: paneID, selectedPanePresentation: presentation
            )
            XCTAssertEqual(TerminalReadinessProjector.uiTestInputReady(snapshot), presentation == .ready)
            XCTAssertEqual(TerminalReadinessProjector.isTerminalStatusReady(snapshot, commandFailureMessage: nil), presentation == .ready)
            let expected: TerminalRuntimeState = switch presentation {
            case .pending, .awaitingFrame: .connecting
            case .ready: .connected
            case .failed(let reason): .disconnected(reason)
            }
            XCTAssertEqual(TerminalReadinessProjector.runtimeState(snapshot), expected)
            if presentation == .failed(failure) {
                XCTAssertEqual(GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                    readiness: snapshot, commandFailureMessage: "less important command failure",
                    debugStatus: "", registryDebugSummary: ""
                ), .failed(message: failure.message, reason: failure))
            }
        }
    }

    /// A session the root doesn't show draws nothing, so it reads as connected once its focused pane is
    /// live. Typing and the screen's own readiness still wait for a drawn frame.
    func testASessionThatIsNotShownIsConnectedWithoutADrawnFrame() {
        let paneID = UUID()
        let failure = TerminalDisconnectReason(kind: .runtime, message: "renderer failed")
        let cases: [(TerminalPanePresentation, isShown: Bool, TerminalRuntimeState)] = [
            (.awaitingFrame, false, .connected),
            (.ready, false, .connected),
            (.pending, false, .connecting),
            (.failed(failure), false, .disconnected(failure)),
            (.awaitingFrame, true, .connecting),
            (.ready, true, .connected),
        ]
        for (presentation, isShown, expected) in cases {
            let snapshot = TerminalReadinessProjector.snapshot(
                phase: .running, transportWritable: true, topLevelCount: 1,
                selectedActiveLeafID: paneID, selectedPanePresentation: presentation, isShown: isShown
            )
            XCTAssertEqual(
                TerminalReadinessProjector.runtimeState(snapshot), expected,
                "\(presentation), shown: \(isShown)"
            )
            XCTAssertEqual(TerminalReadinessProjector.canSubmitInput(snapshot), presentation == .ready)
            XCTAssertEqual(
                TerminalReadinessProjector.isTerminalStatusReady(snapshot, commandFailureMessage: nil),
                presentation == .ready
            )
        }

        // Not shown still needs a writable transport, a focused pane and a window.
        let unready = [
            TerminalReadinessProjector.snapshot(
                phase: .running, transportWritable: false, topLevelCount: 1,
                selectedActiveLeafID: paneID, selectedPanePresentation: .awaitingFrame, isShown: false
            ),
            TerminalReadinessProjector.snapshot(
                phase: .running, transportWritable: true, topLevelCount: 1,
                selectedActiveLeafID: nil, selectedPanePresentation: .awaitingFrame, isShown: false
            ),
            TerminalReadinessProjector.snapshot(
                phase: .running, transportWritable: true, topLevelCount: 0,
                selectedActiveLeafID: paneID, selectedPanePresentation: .awaitingFrame, isShown: false
            ),
            TerminalReadinessProjector.snapshot(
                phase: .starting, transportWritable: true, topLevelCount: 1,
                selectedActiveLeafID: paneID, selectedPanePresentation: .awaitingFrame, isShown: false
            ),
        ]
        for snapshot in unready {
            XCTAssertEqual(TerminalReadinessProjector.runtimeState(snapshot), .connecting)
        }
    }

    func testCompositeLayoutUsesExactSharedCellMetricWithoutScaling() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 300),
            grid: .init(columns: 80, rows: 24),
            cellMetrics: .init(
                pixelWidth: 8,
                pixelHeight: 16,
                contentScale: 2
            )
        ))

        XCTAssertEqual(layout.cellSize, CGSize(width: 4, height: 8))
        XCTAssertEqual(layout.canvasSize, CGSize(width: 320, height: 192))
        XCTAssertEqual(layout.origin, CGPoint(x: 40, y: 0))
        XCTAssertEqual(
            layout.frame(for: .init(x: 0, y: 0, columns: 39, rows: 24)),
            CGRect(x: 40, y: 0, width: 156, height: 192)
        )
        XCTAssertEqual(
            layout.frame(for: .init(x: 40, y: 0, columns: 40, rows: 24)),
            CGRect(x: 200, y: 0, width: 160, height: 192)
        )
    }

    /// Ghostty's renderer draws the floor of the surface's points times the scale. 36 columns and 70 rows of a
    /// 35 x 67 px cell at 3x, with 14 overscan rows split below and above, is a 1260 x 5628 px surface: its frame
    /// must floor back to that for every split. Summed row heights came to 1875.9999 pt for some, one pixel
    /// short, and the pane never showed its first frame.
    func testASurfaceFrameFloorsToItsPixelSizeAt36ColumnsAnd84RowsOn3x() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 430, height: 932),
            grid: .init(columns: 36, rows: 70),
            cellMetrics: .init(pixelWidth: 35, pixelHeight: 67, contentScale: 3)
        ))
        let pane = GhosttyTerminalGridRect(x: 0, y: 0, columns: 36, rows: 70)

        for below in UInt32(0)...14 {
            let frame = layout.surfaceFrame(for: pane, rowsBelow: below, rowsAbove: 14 - below)
            XCTAssertEqual(Int(frame.width * 3), 1260, "below \(below)")
            XCTAssertEqual(Int(frame.height * 3), 5628, "below \(below)")
            XCTAssertEqual(frame.minY, layout.origin.y - CGFloat(14 - below) * 67 / 3, accuracy: 1e-9)
        }
    }

    /// A grid wider than the viewport (a wider client owns the window) is fitted to its width: the panes show at
    /// that scale from the left edge, top unchanged, and a pane's points map onto the fitted canvas in proportion.
    func testAWiderGridIsFittedToTheViewportsWidth() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 800),
            grid: .init(columns: 160, rows: 40),
            cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 2),
            gridShift: 3
        ))

        XCTAssertEqual(layout.canvasSize.width, 640)
        XCTAssertEqual(layout.fitScale, 0.625)
        let fitted = layout.fitted
        XCTAssertEqual(fitted.fitScale, 1)
        XCTAssertEqual(fitted.origin, CGPoint(x: 0, y: 3))
        XCTAssertEqual(fitted.canvasSize, CGSize(width: 400, height: 200))
        XCTAssertEqual(fitted.cellSize, CGSize(width: 2.5, height: 5))
        let pane = CGRect(x: 320, y: 3, width: 320, height: 160)
        XCTAssertEqual(layout.fittedFrame(pane), CGRect(x: 200, y: 3, width: 200, height: 100))
    }

    /// A grid as wide as the chosen width fits it, so it isn't scaled, and can pan the width beyond the screen.
    func testAGridAsWideAsTheChosenWidthIsNotScaled() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 800),
            grid: .init(columns: 100, rows: 40),
            cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 1),
            widthFactor: 2
        ))

        XCTAssertEqual(layout.fitScale, 1)
        XCTAssertEqual(layout.maxPanOffset, 400)
    }

    /// A grid wider than the chosen width is fitted to that width, not to the screen's.
    func testAGridWiderThanTheChosenWidthIsFittedToIt() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 800),
            grid: .init(columns: 300, rows: 40),
            cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 1),
            widthFactor: 2
        ))

        XCTAssertEqual(layout.fitScale, 800.0 / 2400.0)
        XCTAssertEqual(layout.fitted.maxPanOffset, layout.maxPanOffset)
    }

    /// While a pinch resizes the text the panes keep the fit scale they showed at, so a larger font draws larger on
    /// screen before tmux takes the new size: the canvas outgrows the width rather than being fitted back down.
    func testAHeldFitScaleKeepsALargerFontLarger() throws {
        let grid = GhosttyTerminalGridSize(columns: 50, rows: 40)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let before = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: bounds, grid: grid, cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 1)
        ))
        XCTAssertEqual(before.fitScale, 1)
        let larger = GhosttyTerminalCellDisplayMetrics(pixelWidth: 12, pixelHeight: 24, contentScale: 1)
        let fitted = try XCTUnwrap(GhosttyCompositeViewportLayout(bounds: bounds, grid: grid, cellMetrics: larger))
        XCTAssertEqual(
            fitted.fitted.cellSize.width, before.cellSize.width, accuracy: 0.001, "fitting undoes the larger font"
        )

        let held = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: bounds, grid: grid, cellMetrics: larger, heldFitScale: before.fitScale
        ))
        XCTAssertEqual(held.fitScale, 1)
        XCTAssertEqual(held.fitted.cellSize, CGSize(width: 12, height: 24))
        XCTAssertEqual(held.fitted.canvasSize.width, 600)
        XCTAssertEqual(
            try XCTUnwrap(GhosttyCompositeViewportLayout(
                bounds: bounds, grid: grid, cellMetrics: larger, heldFitScale: 0.5
            )).fitted.cellSize.width,
            6,
            "a window fitted before the pinch keeps that scale"
        )
    }

    /// The pan moves every pane by the same amount, and the fitted layout keeps it.
    func testThePanMovesEveryPaneTheSame() throws {
        func layout(pan: CGFloat) throws -> GhosttyCompositeViewportLayout {
            try XCTUnwrap(GhosttyCompositeViewportLayout(
                bounds: CGRect(x: 0, y: 0, width: 400, height: 800),
                grid: .init(columns: 100, rows: 40),
                cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 1),
                widthFactor: 2,
                panOffset: pan
            ))
        }
        let left = GhosttyTerminalGridRect(x: 0, y: 0, columns: 50, rows: 40)
        let right = GhosttyTerminalGridRect(x: 50, y: 0, columns: 50, rows: 40)
        let still = try layout(pan: 0)
        let panned = try layout(pan: 120)

        XCTAssertEqual(panned.frame(for: left).minX, still.frame(for: left).minX - 120)
        XCTAssertEqual(panned.frame(for: right).minX, still.frame(for: right).minX - 120)
        XCTAssertEqual(panned.fitted.origin.x, -120)
    }

    /// At the screen's width, with no pan, the layout is what it was before the wide terminal.
    func testAtTheScreensWidthTheLayoutIsTodays() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let metrics = GhosttyTerminalCellDisplayMetrics(pixelWidth: 8, pixelHeight: 16, contentScale: 2)
        for columns in [40, 80, 160] as [UInt32] {
            let grid = GhosttyTerminalGridSize(columns: columns, rows: 40)
            let old = GhosttyCompositeViewportLayout(bounds: bounds, grid: grid, cellMetrics: metrics, gridShift: 3)
            let new = GhosttyCompositeViewportLayout(
                bounds: bounds, grid: grid, cellMetrics: metrics, gridShift: 3, widthFactor: 1, panOffset: 0
            )
            XCTAssertEqual(old, new)
            XCTAssertEqual(old?.origin, new?.origin)
        }
        let below = GhosttyCompositeViewportLayout(
            bounds: bounds, grid: .init(columns: 40, rows: 40), cellMetrics: metrics, widthFactor: 0.5, panOffset: .nan
        )
        XCTAssertEqual(below, GhosttyCompositeViewportLayout(
            bounds: bounds, grid: .init(columns: 40, rows: 40), cellMetrics: metrics
        ))
    }

    /// A pan below 0, the rubber band past the window's left end, shows the canvas that far right of its place.
    func testAPanPastTheLeftEndMovesTheCanvasRight() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let metrics = GhosttyTerminalCellDisplayMetrics(pixelWidth: 8, pixelHeight: 16, contentScale: 2)
        let grid = GhosttyTerminalGridSize(columns: 100, rows: 40)
        let still = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: bounds, grid: grid, cellMetrics: metrics, widthFactor: 2, panOffset: 0
        ))
        let past = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: bounds, grid: grid, cellMetrics: metrics, widthFactor: 2, panOffset: -24
        ))
        XCTAssertEqual(past.origin.x, still.origin.x + 24)
    }

    /// A grid that fits isn't scaled.
    func testAGridThatFitsIsNotScaled() throws {
        let layout = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 400, height: 300),
            grid: .init(columns: 80, rows: 24),
            cellMetrics: .init(pixelWidth: 8, pixelHeight: 16, contentScale: 2)
        ))
        XCTAssertEqual(layout.fitScale, 1)
        XCTAssertEqual(layout.fitted, layout)
        let pane = CGRect(x: 40, y: 0, width: 156, height: 192)
        XCTAssertEqual(layout.fittedFrame(pane), pane)
    }

    /// The keyboard closing grows the viewport before the server's taller grid arrives; the
    /// smaller grid must stay where it is meanwhile.
    func testCompositeLayoutKeepsAGridThatDoesNotFillTheViewportInPlaceAsTheViewportGrows() throws {
        let grid = GhosttyTerminalGridSize(columns: 55, rows: 29)
        let cellMetrics = GhosttyTerminalCellDisplayMetrics(pixelWidth: 24, pixelHeight: 53, contentScale: 3)
        let keyboardUp = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 440, height: 520),
            grid: grid,
            cellMetrics: cellMetrics
        ))
        let keyboardDown = try XCTUnwrap(GhosttyCompositeViewportLayout(
            bounds: CGRect(x: 0, y: 0, width: 440, height: 806),
            grid: grid,
            cellMetrics: cellMetrics
        ))
        let pane = GhosttyTerminalGridRect(x: 0, y: 0, columns: 55, rows: 29)

        XCTAssertEqual(keyboardUp.frame(for: pane), keyboardDown.frame(for: pane))
        XCTAssertEqual(keyboardDown.frame(for: pane).minY, 0)
    }

    func testTwoSideBySidePanesShareOneDividerWithTmuxHalfFocusOwnership() throws {
        let leftID = UUID()
        let rightID = UUID()
        let separators = GhosttyPaneSeparatorLayout.segments(for: [
            .init(
                id: leftID,
                frame: .init(x: 0, y: 0, columns: 39, rows: 24)
            ),
            .init(
                id: rightID,
                frame: .init(x: 40, y: 0, columns: 40, rows: 24)
            ),
        ])

        let separator = try XCTUnwrap(separators.first)
        XCTAssertEqual(separators.count, 1)
        XCTAssertEqual(separator.orientation, .vertical)
        XCTAssertEqual(separator.position, 39.5)
        XCTAssertEqual(separator.start, -0.5)
        XCTAssertEqual(separator.end, 24.5)
        XCTAssertEqual(
            separator.focusedRange(focusedPaneID: leftID, paneCount: 2),
            -0.5..<12
        )
        XCTAssertEqual(
            separator.focusedRange(focusedPaneID: rightID, paneCount: 2),
            12..<24.5
        )
    }

    func testTwoStackedPanesShareOneDividerWithTmuxHalfFocusOwnership() throws {
        let topID = UUID()
        let bottomID = UUID()
        let separators = GhosttyPaneSeparatorLayout.segments(for: [
            .init(
                id: topID,
                frame: .init(x: 0, y: 0, columns: 80, rows: 11)
            ),
            .init(
                id: bottomID,
                frame: .init(x: 0, y: 12, columns: 80, rows: 12)
            ),
        ])

        let separator = try XCTUnwrap(separators.first)
        XCTAssertEqual(separators.count, 1)
        XCTAssertEqual(separator.orientation, .horizontal)
        XCTAssertEqual(separator.position, 11.5)
        XCTAssertEqual(
            separator.focusedRange(focusedPaneID: topID, paneCount: 2),
            -0.5..<40
        )
        XCTAssertEqual(
            separator.focusedRange(focusedPaneID: bottomID, paneCount: 2),
            40..<80.5
        )
    }

    func testNestedLayoutHighlightsEveryInternalSegmentAdjacentToFocusedPane() {
        let topLeftID = UUID()
        let bottomLeftID = UUID()
        let rightID = UUID()
        let separators = GhosttyPaneSeparatorLayout.segments(for: [
            .init(
                id: topLeftID,
                frame: .init(x: 0, y: 0, columns: 39, rows: 11)
            ),
            .init(
                id: bottomLeftID,
                frame: .init(x: 0, y: 12, columns: 39, rows: 12)
            ),
            .init(
                id: rightID,
                frame: .init(x: 40, y: 0, columns: 40, rows: 24)
            ),
        ])

        XCTAssertEqual(separators.count, 3)
        let focusedSegments = separators.filter {
            $0.focusedRange(focusedPaneID: rightID, paneCount: 3) != nil
        }
        XCTAssertEqual(focusedSegments.count, 2)
        XCTAssertTrue(focusedSegments.allSatisfy { $0.orientation == .vertical })
        XCTAssertEqual(
            focusedSegments.map { $0.focusedRange(focusedPaneID: rightID, paneCount: 3) },
            [Optional(-0.5..<11.5), Optional(11.5..<24.5)]
        )
    }

    /// The screen draws a line over its cells, `width` points across; a square cap reaches half the
    /// width past each end, so a box's corner closes.
    func testALineIsDrawnOverItsCellsAndASquareCapClosesACorner() {
        let origin = CGPoint(x: 3, y: 0)
        let cell = CGSize(width: 10, height: 20)
        let divider = GhosttyPaneLine(
            orientation: .vertical, position: 39.5, start: -0.5, end: 24.5, ink: .separator, width: 1, cap: .butt
        )
        XCTAssertEqual(divider.frame(origin: origin, cellSize: cell), CGRect(x: 397.5, y: -10, width: 1, height: 500))

        let top = GhosttyPaneLine(
            orientation: .horizontal, position: 0.5, start: 0.5, end: 39.5, ink: .focus, width: 1, cap: .square
        )
        let left = GhosttyPaneLine(
            orientation: .vertical, position: 0.5, start: 0.5, end: 21.5, ink: .focus, width: 1, cap: .square
        )
        let topFrame = top.frame(origin: origin, cellSize: cell)
        let leftFrame = left.frame(origin: origin, cellSize: cell)
        XCTAssertEqual(topFrame, CGRect(x: 7.5, y: 9.5, width: 391, height: 1))
        XCTAssertEqual(leftFrame, CGRect(x: 7.5, y: 9.5, width: 1, height: 421))
        XCTAssertEqual(topFrame.minX, leftFrame.minX, "the corner has no notch")
        XCTAssertEqual(topFrame.minY, leftFrame.minY, "the corner has no notch")
    }

    /// tmux's lines for a window: each separator, then the accent along the focused pane's side, as the
    /// screen has always drawn them; none for one pane or a zoomed window.
    func testTmuxLinesAreItsSeparatorsThenTheFocusedPanesAccent() {
        func pane(_ id: UUID, _ frame: GhosttyTerminalGridRect, visible: Bool = true, focused: Bool = false)
            -> GhosttyTerminalViewportPresentationProjection.Pane
        {
            .init(
                id: id, normalFrame: frame, visibleFrame: visible ? frame : nil, isFocused: focused,
                currentCommand: "", currentPath: ""
            )
        }
        let left = UUID()
        let right = UUID()
        let panes = [
            pane(left, .init(x: 0, y: 0, columns: 39, rows: 24)),
            pane(right, .init(x: 40, y: 0, columns: 40, rows: 24), focused: true),
        ]
        XCTAssertEqual(GhosttyPaneSeparatorLayout.lines(for: panes), [
            GhosttyPaneLine(orientation: .vertical, position: 39.5, start: -0.5, end: 24.5, ink: .separator, width: 1, cap: .butt),
            GhosttyPaneLine(orientation: .vertical, position: 39.5, start: 12, end: 24.5, ink: .focus, width: 2, cap: .butt),
        ])
        XCTAssertEqual(GhosttyPaneSeparatorLayout.lines(for: [panes[1]]), [])
        XCTAssertEqual(GhosttyPaneSeparatorLayout.lines(for: [
            pane(left, .init(x: 0, y: 0, columns: 39, rows: 24), visible: false),
            pane(right, .init(x: 0, y: 0, columns: 80, rows: 24), focused: true),
        ]), [])
    }

    private func overviewPane(_ id: UUID, _ frame: GhosttyTerminalGridRect, focused: Bool = false)
        -> GhosttyTerminalViewportPresentationProjection.Pane
    {
        .init(
            id: id, normalFrame: frame, visibleFrame: frame, isFocused: focused,
            currentCommand: "", currentPath: ""
        )
    }

    /// In the overview the selected pane is boxed in the accent: its inner side on the separator's middle,
    /// the others on the window's border. The lines keep only the separator.
    func testOverviewOutlinesTheFocusedPane() {
        let panes = [
            overviewPane(UUID(), .init(x: 0, y: 0, columns: 39, rows: 24)),
            overviewPane(UUID(), .init(x: 40, y: 0, columns: 40, rows: 24), focused: true),
        ]
        XCTAssertEqual(GhosttyPaneSeparatorLayout.lines(for: panes, outlinesFocusedPane: true), [
            GhosttyPaneLine(orientation: .vertical, position: 39.5, start: -0.5, end: 24.5, ink: .separator, width: 1, cap: .butt),
        ])
        XCTAssertEqual(
            GhosttyPaneSeparatorLayout.outline(for: panes),
            GhosttyPaneOutline(left: 39.5, top: 0, right: 80, bottom: 24, windowEdges: [.top, .right, .bottom])
        )
    }

    /// A pane under another keeps its top side on the split line, and only its bottom on the window's border.
    func testOutlineOfTheLowerPaneOfATopBottomSplit() {
        let panes = [
            overviewPane(UUID(), .init(x: 0, y: 0, columns: 80, rows: 12)),
            overviewPane(UUID(), .init(x: 0, y: 13, columns: 80, rows: 11), focused: true),
        ]
        XCTAssertEqual(
            GhosttyPaneSeparatorLayout.outline(for: panes),
            GhosttyPaneOutline(left: 0, top: 12.5, right: 80, bottom: 24, windowEdges: [.left, .right, .bottom])
        )
    }

    /// The top and bottom sides on the window's border run to the screen's edges, half a line inside them;
    /// the left and right ones stay half a line inside the canvas; the inner side stays on the split line.
    /// Only the corners on the screen's corners are rounded, concentric with the display's.
    func testOutlineStrokeRunsToTheScreenEdgesWithRoundedScreenCorners() {
        let outline = GhosttyPaneOutline(left: 39.5, top: 0, right: 80, bottom: 24, windowEdges: [.top, .right, .bottom])
        // An 80 by 24 grid of 10 by 20 cells, 5 points in from the screen's left, the screen 100 points above
        // the grid and 80 below it.
        let screen = CGRect(x: 0, y: 0, width: 810, height: 660)
        let stroke = outline.stroke(
            origin: CGPoint(x: 5, y: 100), cellSize: CGSize(width: 10, height: 20),
            screen: screen, displayCornerRadius: 55
        )
        XCTAssertEqual(stroke.rect, CGRect(x: 400, y: 1, width: 404, height: 658))
        XCTAssertEqual(stroke.topLeft, 0, "a corner on the split line stays square")
        XCTAssertEqual(stroke.bottomLeft, 0)
        // 5 points between the stroke's outer edge and the screen's right edge: 55 - 5, less half the line.
        XCTAssertEqual(stroke.topRight, 49)
        XCTAssertEqual(stroke.bottomRight, 49)
        let outer = stroke.path.boundingBoxOfPath.insetBy(dx: -GhosttyPaneOutline.width / 2, dy: -GhosttyPaneOutline.width / 2)
        XCTAssertTrue(screen.contains(outer), "the whole stroke stays on the screen")
    }

    func testOutlineCornersStaySquareOffTheScreenCorners() {
        let outline = GhosttyPaneOutline(left: 0, top: 12.5, right: 80, bottom: 24, windowEdges: [.left, .right, .bottom])
        let stroke = outline.stroke(
            origin: CGPoint(x: 5, y: 100), cellSize: CGSize(width: 10, height: 20),
            screen: CGRect(x: 0, y: 0, width: 810, height: 660), displayCornerRadius: 55
        )
        XCTAssertEqual(stroke.rect, CGRect(x: 6, y: 350, width: 798, height: 309))
        XCTAssertEqual([stroke.topLeft, stroke.topRight], [0, 0], "the top side is on the split line")
        XCTAssertEqual([stroke.bottomLeft, stroke.bottomRight], [49, 49])

        let square = outline.stroke(
            origin: CGPoint(x: 5, y: 100), cellSize: CGSize(width: 10, height: 20),
            screen: CGRect(x: 0, y: 0, width: 810, height: 660), displayCornerRadius: 0
        )
        XCTAssertEqual([square.bottomLeft, square.bottomRight], [0, 0], "a screen without rounded corners")
    }

    func testDisplayCornerRadiusByScreen() {
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 402, height: 874), scale: 3, isPad: false, hasHomeIndicator: true), 62)
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 874, height: 402), scale: 3, isPad: false, hasHomeIndicator: true), 62, "landscape")
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 414, height: 896), scale: 2, isPad: false, hasHomeIndicator: true), 41.5)
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 414, height: 896), scale: 3, isPad: false, hasHomeIndicator: true), 39)
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 500, height: 1000), scale: 3, isPad: false, hasHomeIndicator: true), 39, "an unknown iPhone")
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 375, height: 667), scale: 2, isPad: false, hasHomeIndicator: false), 0, "a home button")
        XCTAssertEqual(DisplayCornerRadius.points(portraitSize: CGSize(width: 834, height: 1194), scale: 2, isPad: true, hasHomeIndicator: true), 18)
    }

    func testOutlineIsOffWhenNotRequested() {
        let panes = [
            overviewPane(UUID(), .init(x: 0, y: 0, columns: 39, rows: 24)),
            overviewPane(UUID(), .init(x: 40, y: 0, columns: 40, rows: 24), focused: true),
        ]
        XCTAssertEqual(
            GhosttyPaneSeparatorLayout.lines(for: panes, outlinesFocusedPane: false),
            GhosttyPaneSeparatorLayout.lines(for: panes)
        )
        XCTAssertEqual(GhosttyPaneSeparatorLayout.lines(for: [panes[1]], outlinesFocusedPane: true), [])
        XCTAssertNil(GhosttyPaneSeparatorLayout.outline(for: [panes[1]]), "one pane has no outline")
    }

    func testSinglePaneHasNoSeparatorOrFocusMarker() {
        let paneID = UUID()
        XCTAssertTrue(
            GhosttyPaneSeparatorLayout.segments(for: [
                .init(
                    id: paneID,
                    frame: .init(x: 0, y: 0, columns: 80, rows: 24)
                ),
            ]).isEmpty
        )
    }

    func testReadinessProjectionReportsRuntimeStateSemantics() {
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport ended: closed"
        )
        let cases: [(TerminalReadinessSnapshot, TerminalRuntimeState)] = [
            (
                Self.readinessSnapshot(phase: .idle, focused: false),
                .connecting
            ),
            (
                Self.readinessSnapshot(phase: .starting, focused: true),
                .connecting
            ),
            (
                Self.readinessSnapshot(phase: .running, focused: false),
                .connecting
            ),
            (
                Self.readinessSnapshot(
                    phase: .running,
                    transportWritable: false,
                    topLevelCount: 0,
                    focused: true
                ),
                .connecting
            ),
            (
                Self.readinessSnapshot(phase: .failed(message: "fallback", reason: reason), focused: false),
                .disconnected(reason)
            ),
            (
                Self.readinessSnapshot(phase: .failed(message: "runtime failed", reason: nil), focused: true),
                .disconnected(
                    TerminalDisconnectReason(
                        kind: .unknown,
                        message: "runtime failed"
                    )
                )
            ),
        ]

        for (readiness, expectedState) in cases {
            XCTAssertEqual(TerminalReadinessProjector.runtimeState(readiness), expectedState)
        }
    }

    func testReadinessProjectionSeparatesInteractionAndTransportInputGates() {
        XCTAssertFalse(
            TerminalReadinessProjector.isInputAvailable(
                Self.readinessSnapshot(phase: .idle, transportWritable: true, focused: true)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isInputAvailable(
                Self.readinessSnapshot(phase: .running, transportWritable: true, focused: false)
            )
        )
        XCTAssertTrue(
            TerminalReadinessProjector.isInputAvailable(
                Self.readinessSnapshot(phase: .running, transportWritable: false, focused: true)
            )
        )

        XCTAssertFalse(
            TerminalReadinessProjector.isTransportAvailableForInput(
                Self.readinessSnapshot(phase: .starting, transportWritable: true, focused: true)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isTransportAvailableForInput(
                Self.readinessSnapshot(phase: .running, transportWritable: false, focused: true)
            )
        )
        XCTAssertTrue(
            TerminalReadinessProjector.isTransportAvailableForInput(
                Self.readinessSnapshot(phase: .running, transportWritable: true, focused: false)
            )
        )

        XCTAssertFalse(
            TerminalReadinessProjector.canSubmitInput(
                Self.readinessSnapshot(phase: .running, transportWritable: true, focused: false)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.canSubmitInput(
                Self.readinessSnapshot(phase: .running, transportWritable: false, focused: true)
            )
        )
        XCTAssertTrue(
            TerminalReadinessProjector.canSubmitInput(
                Self.readinessSnapshot(phase: .running, transportWritable: true, focused: true)
            )
        )
    }

    func testScalarCanSubmitInputProjectionMatchesSnapshotProjection() {
        let cases: [TerminalReadinessSnapshot] = [
            Self.readinessSnapshot(phase: .idle, transportWritable: true, focused: true),
            Self.readinessSnapshot(phase: .starting, transportWritable: true, focused: true),
            Self.readinessSnapshot(phase: .running, transportWritable: false, focused: true),
            Self.readinessSnapshot(phase: .running, transportWritable: true, focused: false),
            Self.readinessSnapshot(phase: .running, transportWritable: true, focused: true),
        ]

        for snapshot in cases {
            XCTAssertEqual(
                TerminalReadinessProjector.canSubmitInput(
                    phase: snapshot.phase,
                    transportWritable: snapshot.transportWritable,
                    hasFocusedSurface: snapshot.hasFocusedSurface
                ),
                TerminalReadinessProjector.canSubmitInput(snapshot)
            )
        }
    }

    func testStatusAndInputReadinessBothRequirePresentedSelectedPane() {
        let statusReadyWithoutFocusedSurface = Self.readinessSnapshot(
            phase: .running,
            transportWritable: true,
            topLevelCount: 1,
            focused: false
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isTerminalStatusReady(
                statusReadyWithoutFocusedSurface,
                commandFailureMessage: nil
            )
        )
        XCTAssertFalse(TerminalReadinessProjector.uiTestInputReady(statusReadyWithoutFocusedSurface))

        let notTransportWritable = Self.readinessSnapshot(
            phase: .running,
            transportWritable: false,
            topLevelCount: 1,
            focused: true
        )
        XCTAssertFalse(TerminalReadinessProjector.uiTestInputReady(notTransportWritable))

        let inputReady = Self.readinessSnapshot(
            phase: .running,
            transportWritable: true,
            topLevelCount: 1,
            focused: true
        )
        XCTAssertTrue(TerminalReadinessProjector.uiTestInputReady(inputReady))

        XCTAssertFalse(
            TerminalReadinessProjector.uiTestInputReady(
                Self.readinessSnapshot(phase: .starting, transportWritable: true, focused: true)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.uiTestInputReady(
                Self.readinessSnapshot(
                    phase: .failed(message: "failed", reason: nil),
                    transportWritable: true,
                    focused: true
                )
            )
        )
        XCTAssertEqual(
            TerminalReadinessProjector.uiTestInputReady(inputReady),
            TerminalReadinessProjector.canSubmitInput(inputReady)
        )
    }

    func testReadinessProjectionPreservesStatusAndTraceConditions() {
        XCTAssertTrue(
            TerminalReadinessProjector.isWaitingForPanes(
                phase: .running,
                topLevelCount: 0
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isWaitingForPanes(
                phase: .failed(message: "runtime failed", reason: nil),
                topLevelCount: 0
            )
        )

        XCTAssertFalse(
            TerminalReadinessProjector.isTerminalStatusReady(
                Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: false),
                commandFailureMessage: nil
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isTerminalStatusReady(
                Self.readinessSnapshot(phase: .running, topLevelCount: 1, focused: true),
                commandFailureMessage: "tmux command failed"
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.isTerminalStatusReady(
                Self.readinessSnapshot(phase: .running, topLevelCount: 1, focused: false),
                commandFailureMessage: nil
            )
        )

        XCTAssertFalse(
            TerminalReadinessProjector.shouldTraceTerminalReady(
                Self.readinessSnapshot(phase: .starting, topLevelCount: 1, focused: true)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.shouldTraceTerminalReady(
                Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: true)
            )
        )
        XCTAssertFalse(
            TerminalReadinessProjector.shouldTraceTerminalReady(
                Self.readinessSnapshot(phase: .running, topLevelCount: 1, focused: false)
            )
        )
    }

    func testStatusOverlayProjectionPreservesStatePrecedence() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .idle, topLevelCount: 0, focused: false),
                commandFailureMessage: "ignored",
                debugStatus: "idle debug",
                registryDebugSummary: "idle registry"
            ),
            .starting
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .starting, topLevelCount: 0, focused: false),
                commandFailureMessage: nil,
                debugStatus: "starting debug",
                registryDebugSummary: "starting registry"
            ),
            .starting
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(
                    phase: .failed(message: "transport lost", reason: nil),
                    topLevelCount: 1,
                    focused: true
                ),
                commandFailureMessage: "ignored",
                debugStatus: "failed debug",
                registryDebugSummary: "failed registry"
            ),
            .failed(message: "transport lost", reason: nil)
        )
    }

    func testStatusOverlayProjectionPreservesHostKeyChallengeReason() {
        let challenge = SSHHostKeyTrustChallenge(
            kind: .changed,
            serverID: UUID(uuidString: "7b882734-5e15-48dd-a48c-40ff7b8906db")!,
            host: "macbook.local",
            trustedKeyType: "ssh-ed25519",
            trustedOpenSSHPublicKey: "ssh-ed25519 trusted",
            receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: "ssh-ed25519 received"
        )
        let reason = TerminalDisconnectReason(
            kind: .hostKey,
            message: "Host key changed",
            hostKeyChallenge: challenge
        )

        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(
                    phase: .failed(message: "Host key changed", reason: reason),
                    topLevelCount: 1,
                    focused: true
                ),
                commandFailureMessage: nil,
                debugStatus: "failed debug",
                registryDebugSummary: "failed registry"
            ),
            .failed(message: "Host key changed", reason: reason)
        )
    }

    func testStatusOverlayProjectionPreservesRunningPrecedence() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: false),
                commandFailureMessage: "No space for another pane.",
                debugStatus: "running debug",
                registryDebugSummary: "running registry"
            ),
            .commandFailure("No space for another pane.")
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: false),
                commandFailureMessage: nil,
                debugStatus: "transport started",
                registryDebugSummary: "top=0"
            ),
            .waitingForPanes(
                debugStatus: "transport started",
                registryDebugSummary: "top=0"
            )
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .running, topLevelCount: 1, focused: false),
                commandFailureMessage: nil,
                debugStatus: "transport started",
                registryDebugSummary: "top=1"
            ),
            .waitingForPanes(debugStatus: "transport started", registryDebugSummary: "top=1")
        )
    }

    /// A pane yet to draw its first frame, focused in a session that has drawn (a switch to a pane of a zoomed
    /// window that wasn't on screen), says nothing: the screen holds the frame before it. A session that hasn't
    /// drawn is still opening, and a pane that failed says why.
    func testStatusOverlayProjectionSaysNothingWhileAPaneOfADrawnSessionDrawsItsFirstFrame() {
        func overlay(_ presentation: TerminalPanePresentation, sessionHasDrawn: Bool) -> GhosttyTerminalStatusOverlayProjection {
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: TerminalReadinessProjector.snapshot(
                    phase: .running,
                    transportWritable: true,
                    topLevelCount: 1,
                    selectedActiveLeafID: UUID(),
                    selectedPanePresentation: presentation,
                    sessionHasDrawn: sessionHasDrawn
                ),
                commandFailureMessage: nil,
                debugStatus: "debug",
                registryDebugSummary: "registry"
            )
        }
        XCTAssertEqual(overlay(.pending, sessionHasDrawn: true), .awaitingPaneFrame)
        XCTAssertEqual(overlay(.awaitingFrame, sessionHasDrawn: true), .awaitingPaneFrame)
        XCTAssertEqual(overlay(.ready, sessionHasDrawn: true), .ready)
        XCTAssertEqual(
            overlay(.awaitingFrame, sessionHasDrawn: false),
            .waitingForPanes(debugStatus: "debug", registryDebugSummary: "registry")
        )
        let reason = TerminalDisconnectReason(kind: .runtime, message: "Renderer failed")
        XCTAssertEqual(overlay(.failed(reason), sessionHasDrawn: true), .failed(message: "Renderer failed", reason: reason))
        // Nor is it read as ready for input.
        XCTAssertFalse(
            TerminalReadinessProjector.canSubmitInput(
                TerminalReadinessProjector.snapshot(
                    phase: .running, transportWritable: true, topLevelCount: 1, selectedActiveLeafID: UUID(),
                    selectedPanePresentation: .awaitingFrame, sessionHasDrawn: true
                )
            )
        )
    }

    /// A switch to another tab under way says where it goes over the session's notice and over the screen's
    /// readiness, never as the session opening; a failure says why instead.
    func testStatusOverlayProjectionSaysWhereASwitchGoes() {
        let ready = Self.readinessSnapshot(phase: .running, transportWritable: true, focused: true)
        func overlay(
            _ readiness: TerminalReadinessSnapshot,
            failure: String? = nil,
            notice: String? = nil,
            switchingTo tab: String?
        ) -> GhosttyTerminalStatusOverlayProjection {
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: readiness,
                commandFailureMessage: failure,
                noticeMessage: notice,
                switchingTo: tab,
                debugStatus: "",
                registryDebugSummary: ""
            )
        }
        XCTAssertEqual(overlay(ready, switchingTo: "build"), .switching("build"))
        XCTAssertEqual(overlay(ready, notice: "Copied to clipboard", switchingTo: "build"), .switching("build"))
        XCTAssertEqual(overlay(ready, failure: "tmux: select window failed", switchingTo: "build"), .commandFailure("tmux: select window failed"))
        XCTAssertEqual(overlay(Self.readinessSnapshot(phase: .running, focused: false), switchingTo: "build"), .switching("build"))
        XCTAssertEqual(
            overlay(Self.readinessSnapshot(phase: .failed(message: "lost", reason: nil), focused: true), switchingTo: "build"),
            .failed(message: "lost", reason: nil)
        )
        XCTAssertEqual(overlay(ready, switchingTo: nil), .ready)
    }

    func testViewportProjectionKeepsSurfaceInstanceSeparateFromPaneIdentity() {
        let paneID = UUID()
        let surfaceInstanceID = UUID()
        let snapshot = GhosttyRuntimeSurfaceTopologySnapshot(
            topLevels: [
                GhosttyTopLevelSurface(
                    id: UUID(),
                    leafIDs: [paneID],
                    focusedLeafID: paneID
                ),
            ],
            selectedTopLevelID: nil
        )

        let projection = GhosttyTerminalPresentationProjector
            .terminalScreenPresentationProjection(
                phase: .running,
                transportWritable: true,
                commandFailureMessage: nil,
                debugStatus: "ready",
                registryDebugSummary: "one surface",
                presentedSurfaceID: surfaceInstanceID,
                snapshot: snapshot,
                viewportProjection: .init(
                    windowGrid: nil,
                    cellMetrics: nil,
                    panes: [],
                    paneLines: [],
                    focusedSurfaceID: surfaceInstanceID,
                    isServerZoomed: false,
                    windowCount: 1
                )
            )

        XCTAssertEqual(projection.viewport.focusedSurfaceID, surfaceInstanceID)
        XCTAssertEqual(projection.interaction.selectedActiveLeafID, surfaceInstanceID)
        XCTAssertNotEqual(projection.viewport.focusedSurfaceID, paneID)
    }

    func testWindowSelectionProjectionRemovesControlScalarsOnceAndPreservesUnicode() throws {
        let windowID = UUID()
        let paneID = UUID()
        let snapshot = GhosttyRuntimeSurfaceTopologySnapshot(
            topLevels: [
                GhosttyTopLevelSurface(
                    id: windowID,
                    name: "dé\u{0001}ploy\n-漢字",
                    leafIDs: [paneID],
                    focusedLeafID: paneID
                ),
            ],
            selectedTopLevelID: windowID
        )

        let projection = GhosttyTerminalPresentationProjector
            .windowSelectionSheetRenderProjection(snapshot: snapshot)

        XCTAssertEqual(
            try XCTUnwrap(projection.windows.first).displayName,
            "déploy-漢字"
        )
    }

    func testWindowPreviewCapturePrioritizesTheSelectedWindow() {
        let firstWindowID = UUID()
        let selectedWindowID = UUID()
        let thirdWindowID = UUID()
        let firstPaneID = UUID()
        let selectedPaneID = UUID()
        let thirdPaneID = UUID()
        let snapshot = GhosttyRuntimeSurfaceTopologySnapshot(
            topLevels: [
                GhosttyTopLevelSurface(
                    id: firstWindowID,
                    leafIDs: [firstPaneID],
                    focusedLeafID: firstPaneID
                ),
                GhosttyTopLevelSurface(
                    id: selectedWindowID,
                    leafIDs: [selectedPaneID],
                    focusedLeafID: selectedPaneID
                ),
                GhosttyTopLevelSurface(
                    id: thirdWindowID,
                    leafIDs: [thirdPaneID],
                    focusedLeafID: thirdPaneID
                ),
            ],
            selectedTopLevelID: selectedWindowID
        )

        let projection = GhosttyTerminalPresentationProjector
            .windowSelectionSheetRenderProjection(snapshot: snapshot)

        XCTAssertEqual(
            projection.windows.map(\.id),
            [firstWindowID, selectedWindowID, thirdWindowID],
            "capture priority must not reorder the picker tiles"
        )
        XCTAssertEqual(
            projection.previewLeafIDs,
            [selectedPaneID, firstPaneID, thirdPaneID]
        )
    }

    func testTerminalReadyTraceFieldsPreserveExistingKeysAndAddRawReadinessFacts() throws {
        let workspaceID = try XCTUnwrap(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        let selectedLeafID = try XCTUnwrap(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        let snapshot = TerminalReadinessProjector.snapshot(
            phase: .running,
            transportWritable: true,
            topLevelCount: 2,
            selectedActiveLeafID: selectedLeafID
        )

        XCTAssertEqual(
            TerminalReadinessProjector.terminalReadyTraceFields(
                snapshot,
                managedSurfaceCount: 3,
                workspaceID: workspaceID
            ),
            [
                "topLevels": "2",
                "managedSurfaces": "3",
                "workspaceID": workspaceID.uuidString,
                "phase": "running",
                "transportWritable": "true",
                "selectedActiveLeafID": "AAAAAAAA",
            ]
        )
    }

    /// A reconnect, from any source, keeps the last screen and says so while the new connection comes up.
    func testReconnectingWithAPriorFrameShowsReconnecting() {
        let sources: [TerminalReconnectSource] = [
            .activeSessionTap, .foreground, .manualButton, .transportLoss, .keepaliveTimeout, .restart,
        ]
        for source in sources {
            for phase in [GhosttyTerminalRuntimePhase.idle, .starting] {
                XCTAssertEqual(
                    GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                        readiness: Self.readinessSnapshot(phase: phase, topLevelCount: 0, focused: false),
                        commandFailureMessage: nil,
                        debugStatus: "",
                        registryDebugSummary: "",
                        sessionRuntimeState: .reconnecting(source),
                        hasPriorFrame: true
                    ),
                    .reconnecting,
                    "\(source) \(phase)"
                )
            }
            XCTAssertEqual(
                GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                    readiness: Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: false),
                    commandFailureMessage: nil,
                    debugStatus: "attaching",
                    registryDebugSummary: "top=0",
                    sessionRuntimeState: .reconnecting(source),
                    hasPriorFrame: true
                ),
                .reconnecting,
                "\(source) waiting for panes"
            )
        }
    }

    /// The first connect has no screen to keep, so it opens as before.
    func testReconnectingWithoutAPriorFrameStillStarts() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .starting, topLevelCount: 0, focused: false),
                commandFailureMessage: nil,
                debugStatus: "",
                registryDebugSummary: "",
                sessionRuntimeState: .reconnecting(.transportLoss),
                hasPriorFrame: false
            ),
            .starting
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(phase: .starting, topLevelCount: 0, focused: false),
                commandFailureMessage: nil,
                debugStatus: "",
                registryDebugSummary: "",
                sessionRuntimeState: .disconnected(TerminalDisconnectReason(kind: .transportIO, message: "lost")),
                hasPriorFrame: true
            ),
            .starting
        )
    }

    /// A reconnect that has connected but not drawn yet still shows the last screen, never the opening status.
    func testConnectedWithAPriorFrameShowsReconnectingUntilItDraws() {
        for state: TerminalRuntimeState in [.connected, .connecting] {
            XCTAssertEqual(
                GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                    readiness: Self.readinessSnapshot(phase: .running, topLevelCount: 0, focused: false),
                    commandFailureMessage: nil,
                    debugStatus: "attaching",
                    registryDebugSummary: "top=0",
                    sessionRuntimeState: state,
                    hasPriorFrame: true
                ),
                .reconnecting,
                "\(state)"
            )
            XCTAssertEqual(
                GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                    readiness: Self.readinessSnapshot(
                        phase: .running, transportWritable: true, topLevelCount: 1, focused: true
                    ),
                    commandFailureMessage: nil,
                    debugStatus: "",
                    registryDebugSummary: "",
                    sessionRuntimeState: state,
                    hasPriorFrame: true
                ),
                .ready,
                "\(state)"
            )
        }
    }

    /// A failure and a drawn screen both end the reconnecting pill.
    func testReconnectingGivesWayToFailureAndReady() {
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(
                    phase: .failed(message: "transport lost", reason: nil), topLevelCount: 0, focused: false
                ),
                commandFailureMessage: nil,
                debugStatus: "",
                registryDebugSummary: "",
                sessionRuntimeState: .reconnecting(.keepaliveTimeout),
                hasPriorFrame: true
            ),
            .failed(message: "transport lost", reason: nil)
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.terminalStatusOverlayProjection(
                readiness: Self.readinessSnapshot(
                    phase: .running, transportWritable: true, topLevelCount: 1, focused: true
                ),
                commandFailureMessage: nil,
                debugStatus: "",
                registryDebugSummary: "",
                sessionRuntimeState: .reconnecting(.transportLoss),
                hasPriorFrame: true
            ),
            .ready
        )
    }

    private static func readinessSnapshot(
        phase: GhosttyTerminalRuntimePhase,
        transportWritable: Bool = false,
        topLevelCount: Int = 1,
        focused: Bool
    ) -> TerminalReadinessSnapshot {
        TerminalReadinessProjector.snapshot(
            phase: phase,
            transportWritable: transportWritable,
            topLevelCount: topLevelCount,
            selectedActiveLeafID: focused ? UUID() : nil,
            selectedPanePresentation: focused ? .ready : .pending
        )
    }
}
