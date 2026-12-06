import XCTest

@testable import VoiceMux

/// The mapping between a pane's scroll view offset and its surface's row, over the cell heights a phone really has:
/// a whole number of pixels at 2x or 3x, so a row is often a fraction of a point (17.33, 19.67) that a float holds
/// only nearly. The scroll view's end, and the slide's room past it, must be the pane's bottom row for every history
/// length; one row short leaves the ↓ button up and drops the slide's lift when the scroll comes to rest.
final class GhosttyPaneScrollGeometryTests: XCTestCase {
    /// Row heights in pixels: font sizes from small to large, at each scale.
    private let cellPixels = 30...80
    private let scales: [CGFloat] = [2, 3]
    /// Pane heights in pixels: a split's pane and phones' terminal heights.
    private let panePixels = [1120, 1882, 2100, 2436]
    private let histories = 0...6000
    /// The slide's room in rows, as the composer or the keyboard makes it.
    private let slideRows: CGFloat = 4

    /// One pane's geometry, as `GhosttyPaneScrollContainerView.synchronizeFromSurface` computes it.
    private struct Pane {
        let cellHeight: CGFloat
        let height: CGFloat
        let len: UInt64
        let maxContentOffsetY: CGFloat

        init(cellPixels: Int, panePixels: Int, scale: CGFloat, history: Int) {
            cellHeight = CGFloat(cellPixels) / scale
            height = CGFloat(panePixels) / scale
            len = UInt64(panePixels / cellPixels)
            let state = GhosttySurfaceScrollState(total: len + UInt64(history), offset: 0, len: len, cellOffset: 0)
            let contentHeight = GhosttyPaneScrollGeometry.documentHeight(
                viewportHeight: height, cellHeight: cellHeight, state: state
            )
            maxContentOffsetY = max(0, contentHeight - height)
        }

        func state(history: Int, offset: UInt64 = 0, cellOffset: Double = 0) -> GhosttySurfaceScrollState {
            GhosttySurfaceScrollState(total: len + UInt64(history), offset: offset, len: len, cellOffset: cellOffset)
        }

        func position(_ offsetY: CGFloat, history: Int) -> GhosttyPaneScrollPosition? {
            GhosttyPaneScrollGeometry.position(
                forContentOffsetY: offsetY, cellHeight: cellHeight, state: state(history: history),
                maxContentOffsetY: maxContentOffsetY
            )
        }
    }

    /// Runs `body` over every geometry and returns the failures it reports, with how many there were.
    private func sweep(_ body: (Pane, Int, String) -> String?) -> (count: Int, examples: [String]) {
        var count = 0
        var examples: [String] = []
        for scale in scales {
            for cell in cellPixels {
                for pane in panePixels where pane / cell >= 2 {
                    for history in histories {
                        let geometry = Pane(cellPixels: cell, panePixels: pane, scale: scale, history: history)
                        let name = "px=\(cell) scale=\(Int(scale)) panePx=\(pane) history=\(history)"
                        guard let failure = body(geometry, history, name) else { continue }
                        count += 1
                        if examples.count < 5 { examples.append(failure) }
                    }
                }
            }
        }
        return (count, examples)
    }

    /// The scroll view's end is the bottom row, and so is all of the slide's room past it, which the offset clamps
    /// to the end; a scroll coming to rest there stays there and lifts the surface by the whole slide.
    func testTheEndOfTheScrollIsTheBottomRowForEveryHistory() {
        let result = sweep { pane, history, name in
            let bottom = GhosttyPaneScrollPosition(row: pane.state(history: history).maxRow, cellOffset: 0)
            let slide = slideRows * pane.cellHeight
            let end = pane.maxContentOffsetY
            if let at = pane.position(end, history: history), at != bottom {
                return "\(name): the end maps to \(at), not \(bottom) (maxOffset \(end))"
            }
            if let at = pane.position(end + slide, history: history), at != bottom {
                return "\(name): the slide's top maps to \(at), not \(bottom)"
            }
            if let at = pane.position(end + slide / 2, history: history), at != bottom {
                return "\(name): the slide's middle maps to \(at), not \(bottom)"
            }
            let rest = GhosttyPaneScrollGeometry.restingContentOffsetY(
                target: end + slide, cellHeight: pane.cellHeight, maxContentOffsetY: end, slide: slide
            )
            if rest != end + slide { return "\(name): a rest at the slide's top moved to \(rest)" }
            // The lift is the offset past the end, a difference of two floats: a float's error off, never a row.
            let lift = GhosttyPaneScrollGeometry.surfaceLift(contentOffsetY: rest, maxContentOffsetY: end, slide: slide)
            if abs(lift - slide) > 0.000_001 { return "\(name): the lift at the slide's top is \(lift), not \(slide)" }
            let back = GhosttyPaneScrollGeometry.contentOffsetY(
                for: pane.state(history: history, offset: bottom.row), cellHeight: pane.cellHeight,
                maxContentOffsetY: end
            )
            if back != end { return "\(name): the bottom row maps to \(back), not the end \(end)" }
            return nil
        }
        XCTAssertEqual(result.count, 0, "geometries whose end isn't the bottom row: \(result.examples)")
    }

    /// A row near the bottom maps to an offset that maps back to the same row, on a whole row or part way down
    /// one, and a scroll resting on a whole row near the bottom shows that row.
    func testRowsNearTheBottomMapToTheirOffsetAndBack() {
        let result = sweep { pane, history, name in
            let maxRow = pane.state(history: history).maxRow
            for row in maxRow.saturatingSubtracting(4)..<maxRow {
                for cellOffset in [0, 0.25] {
                    let state = pane.state(history: history, offset: row, cellOffset: cellOffset)
                    let offsetY = GhosttyPaneScrollGeometry.contentOffsetY(
                        for: state, cellHeight: pane.cellHeight, maxContentOffsetY: pane.maxContentOffsetY
                    )
                    guard let back = pane.position(offsetY, history: history) else { return "\(name): no position" }
                    if back.row != row || abs(back.cellOffset - cellOffset) > 0.000_01 {
                        return "\(name): row \(row)+\(cellOffset) maps to \(offsetY) and back to \(back)"
                    }
                }
                let rest = GhosttyPaneScrollGeometry.restingContentOffsetY(
                    target: CGFloat(row) * pane.cellHeight + pane.cellHeight / 4, cellHeight: pane.cellHeight,
                    maxContentOffsetY: pane.maxContentOffsetY, slide: slideRows * pane.cellHeight
                )
                // Within half a row of the bottom a rest goes to the bottom, which needn't be a whole row down, and
                // past it into the slide's rows.
                let expected = rest >= pane.maxContentOffsetY ? maxRow : row
                if let back = pane.position(rest, history: history), back != .init(row: expected, cellOffset: 0) {
                    return "\(name): a rest on row \(row) at \(rest) shows \(back)"
                }
            }
            return nil
        }
        XCTAssertEqual(result.count, 0, "geometries whose rows near the bottom don't map back: \(result.examples)")
    }

    /// An offset at or past half a row above the end is the bottom row, as a scroll's rest within half a row of
    /// the end goes to the end (`restingContentOffsetY`): the two can't disagree. Further up it is a row above.
    func testAnOffsetWithinHalfARowOfTheEndIsTheBottom() {
        let pane = Pane(cellPixels: 52, panePixels: 2100, scale: 3, history: 500)
        let maxRow = pane.state(history: 500).maxRow
        let bottom = GhosttyPaneScrollPosition(row: maxRow, cellOffset: 0)
        let end = pane.maxContentOffsetY
        XCTAssertEqual(pane.position(end - 1.0 / 3, history: 500), bottom)
        XCTAssertEqual(pane.position(end - pane.cellHeight / 2, history: 500), bottom)
        let above = pane.position(end - pane.cellHeight / 2 - 1.0 / 3, history: 500)
        XCTAssertEqual(above?.row, maxRow - 1)
        XCTAssertEqual(above?.cellOffset ?? 0, 0.5 - 1.0 / 3 / Double(pane.cellHeight), accuracy: 0.000_1)
        XCTAssertEqual(
            pane.position(end - pane.cellHeight, history: 500),
            GhosttyPaneScrollPosition(row: maxRow - 1, cellOffset: 0)
        )
        // Where a rest goes to the end, the offset is already the bottom row.
        for target in stride(from: end - pane.cellHeight, through: end, by: 1.0 / 3) {
            let rest = GhosttyPaneScrollGeometry.restingContentOffsetY(
                target: target, cellHeight: pane.cellHeight, maxContentOffsetY: end
            )
            XCTAssertEqual(
                rest == end, pane.position(target, history: 500) == bottom,
                "a rest from \(target) goes to \(rest), but the offset maps to \(String(describing: pane.position(target, history: 500)))"
            )
        }
    }

    /// A row height that isn't a whole number of points, 20.333, in a 700 pt pane: for every history length from 1
    /// to 2000 the scroll view's end is the bottom row.
    func testTheEndIsTheBottomRowWithARowOf20Point333() {
        let cellHeight: CGFloat = 20.333
        let height: CGFloat = 700
        let len = UInt64((height / cellHeight).rounded(.down))
        var failures: [String] = []
        for history in 1...2000 {
            let state = GhosttySurfaceScrollState(total: len + UInt64(history), offset: 0, len: len, cellOffset: 0)
            let maxOffset = GhosttyPaneScrollGeometry.documentHeight(
                viewportHeight: height, cellHeight: cellHeight, state: state
            ) - height
            let at = GhosttyPaneScrollGeometry.position(
                forContentOffsetY: maxOffset, cellHeight: cellHeight, state: state, maxContentOffsetY: maxOffset
            )
            if at != GhosttyPaneScrollPosition(row: state.maxRow, cellOffset: 0) {
                failures.append("history=\(history): \(String(describing: at)), maxRow \(state.maxRow)")
            }
        }
        XCTAssertEqual(failures.count, 0, "histories whose end isn't the bottom row: \(failures.prefix(5))")
    }
}

private extension UInt64 {
    func saturatingSubtracting(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
}
