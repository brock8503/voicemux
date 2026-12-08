import XCTest
@testable import VoiceMux

final class TerminalNavigationGridTests: XCTestCase {
    func testIndexLabelsRightAlignOnTheColon() {
        XCTAssertEqual(TerminalNavigationIndexColumn.digits([9, 10, nil]), 2)
        XCTAssertEqual(TerminalNavigationIndexColumn.digits([9]), 2, "at least two, so 9 to 10 moves nothing")
        XCTAssertEqual(TerminalNavigationIndexColumn.digits([100, 3]), 3)
        XCTAssertEqual(TerminalNavigationIndexColumn.label(9, digits: 2), "\u{2007}9:")
        XCTAssertEqual(TerminalNavigationIndexColumn.label(10, digits: 2), "10:")
        XCTAssertEqual(
            TerminalNavigationIndexColumn.label(9, digits: 2).count,
            TerminalNavigationIndexColumn.label(10, digits: 2).count
        )
        XCTAssertEqual(TerminalNavigationIndexColumn.digits([nil]), 0)
    }

    func testWindowsOrderByTmuxIndexWhenAllKnown() {
        func projection(_ indexes: [Int?]) -> GhosttyWindowSelectionSheetRenderProjection {
            let windows = indexes.enumerated().map { position, index in
                GhosttyWindowSelectionSheetRenderProjection.Window(
                    id: UUID(), displayName: "w\(position)", displayIndex: position + 1, totalCount: indexes.count,
                    paneCount: 1, isSelected: position == 0, focusedPreviewPaneID: nil, tmuxIndex: index
                )
            }
            return GhosttyWindowSelectionSheetRenderProjection(windows: windows, selectedWindowID: nil, previewLeafIDs: [])
        }
        XCTAssertEqual(TerminalNavigationProjection.windows(projection([10, 8, 9])).map(\.index), [8, 9, 10])
        XCTAssertEqual(TerminalNavigationProjection.windows(projection([10, nil, 9])).map(\.index), [10, nil, 9])
    }

    func testRowsWithoutAnIndexKeepTheColumnWhenAnyRowHasOne() throws {
        let known = try XCTUnwrap(TerminalNavigationIndexColumn.cell(9, digits: 2))
        let unknown = try XCTUnwrap(TerminalNavigationIndexColumn.cell(nil, digits: 2))
        XCTAssertFalse(known.isBlank)
        XCTAssertTrue(unknown.isBlank)
        XCTAssertEqual(known.text.count, unknown.text.count)
        XCTAssertNil(TerminalNavigationIndexColumn.cell(nil, digits: 0))
    }
}
