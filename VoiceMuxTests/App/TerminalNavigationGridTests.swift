import UIKit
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

    // MARK: The menu's width and the pane grid

    func testMenuWidthClampsBetween280And420() {
        XCTAssertEqual(TerminalNavigationMenu.width(available: 320), 288, "the smallest phone keeps 16 pt a side")
        XCTAssertEqual(TerminalNavigationMenu.width(available: 390), 358)
        XCTAssertEqual(TerminalNavigationMenu.width(available: 200), 280)
        XCTAssertEqual(TerminalNavigationMenu.width(available: 932), 420, "landscape stops at the cap")
    }

    func testScreenWidthsGiveTheirTilesARow() {
        let rows = [320, 375, 390, 430, 932].map {
            TerminalNavigationGrids.columns(menuWidth: TerminalNavigationMenu.width(available: CGFloat($0)))
        }
        XCTAssertEqual(rows, [3, 4, 4, 4, 5], "320 -> 288, 375 -> 343, 390 -> 358, 430 -> 398, 932 -> 420")
    }

    /// VoiceOver names what a tile acts on; the tile shows only the verb.
    func testPaneTilesReadTheirObject() {
        let tiles = TerminalNavigationGrids.paneTiles(Self.pane(renameField: nil), isZoomed: false, canMove: true)
        XCTAssertEqual(tiles.map(\.accessibilityLabel), ["Go to pane", "Zoom pane", "Rename pane", "Move pane", "Close pane"])
        XCTAssertEqual(tiles.map(\.title), ["Go to", "Zoom", "Rename", "Move", "Close"])
    }

    /// The grid header stops growing at headline's largest size short of the accessibility sizes.
    func testGridHeaderStopsGrowingBeforeTheAccessibilitySizes() {
        func headline(_ category: UIContentSizeCategory) -> CGFloat {
            UIFont.preferredFont(forTextStyle: .headline, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
        }
        XCTAssertEqual(TerminalNavigationMenu.maxGridHeaderPointSize, headline(.extraExtraExtraLarge))
        XCTAssertEqual(TerminalNavigationMenu.gridHeaderPointSize(headline(.accessibilityExtraExtraExtraLarge)), headline(.extraExtraExtraLarge))
        XCTAssertEqual(TerminalNavigationMenu.gridHeaderPointSize(headline(.large)), headline(.large))
    }

    func testTilesFlowThreeFourFiveAcross() {
        XCTAssertEqual(TerminalNavigationGrids.columns(menuWidth: 280), 3)
        XCTAssertEqual(TerminalNavigationGrids.columns(menuWidth: 288), 3)
        XCTAssertEqual(TerminalNavigationGrids.columns(menuWidth: 343), 4)
        XCTAssertEqual(TerminalNavigationGrids.columns(menuWidth: 358), 4)
        XCTAssertEqual(TerminalNavigationGrids.columns(menuWidth: 420), 5)
    }

    func testPaneTilesInOrder() {
        let named = Self.pane(renameField: TerminalRenameField(name: "vim", placeholder: "Pane name"))
        let tiles = TerminalNavigationGrids.paneTiles(named, isZoomed: false, canMove: true)
        XCTAssertEqual(tiles.map(\.title), ["Go to", "Zoom", "Rename", "Move", "Close"])
        XCTAssertEqual(tiles.map(\.action), [.goTo, .zoom, .rename, .move, .close])
        XCTAssertEqual(tiles.filter(\.isDestructive).map(\.title), ["Close"])
        XCTAssertTrue(tiles[2].isEnabled, "a pane with a rename field renames")
        XCTAssertTrue(tiles[3].isEnabled, "a pane with another to join moves")
        let alone = TerminalNavigationGrids.paneTiles(named, isZoomed: false, canMove: false)
        XCTAssertEqual(alone.map(\.action), [.goTo, .zoom, .rename, .move, .close])
        XCTAssertFalse(alone[3].isEnabled, "no other pane to join, no Move")

        let unnamed = TerminalNavigationGrids.paneTiles(Self.pane(renameField: nil), isZoomed: true, canMove: true)
        XCTAssertEqual(unnamed.count, 5, "a tile that can't act stays in place, disabled")
        XCTAssertFalse(unnamed[2].isEnabled, "no rename field, no Rename")
        XCTAssertEqual(unnamed[1].title, "Unzoom")
        XCTAssertEqual(unnamed[1].action, .unzoom)
        XCTAssertEqual(
            tiles.map(\.identifier),
            ["open", "zoom", "rename", "move", "close"].map { "terminal.navigation.pane-action.\($0)" }
        )
    }

    func testEveryTileSymbolExists() {
        for tile in Self.everyTile {
            XCTAssertNotNil(UIImage(systemName: tile.systemImage), "\(tile.title): \(tile.systemImage)")
        }
    }

    /// At the largest size a tile's label is drawn, every title fits the tile in two lines without breaking a word,
    /// before the 0.7 minimum scale is needed.
    func testEveryTileLabelFitsTwoLinesAtCaption2() {
        XCTAssertEqual(TerminalNavigationTile.maxLines, 2)
        let largest = UIFont.preferredFont(
            forTextStyle: .caption2, compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        ).pointSize
        XCTAssertEqual(TerminalNavigationTile.labelPointSize(largest), TerminalNavigationTile.maxLabelPointSize)
        let font = VoiceMuxFont.uiFixed(TerminalNavigationTile.maxLabelPointSize, weight: .medium)
        let width = TerminalNavigationTile.labelWidth
        for tile in Self.everyTile {
            for word in tile.title.split(separator: " ") {
                let wordWidth = (String(word) as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(wordWidth, width, "\(tile.title): \(word) breaks")
            }
            let height = (tile.title as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil
            ).height
            XCTAssertLessThanOrEqual((height / font.lineHeight).rounded(), CGFloat(TerminalNavigationTile.maxLines), tile.title)
        }
    }

    private static var everyTile: [TerminalNavigationTile] {
        let pane = pane(renameField: nil)
        return TerminalNavigationGrids.paneTiles(pane, isZoomed: false, canMove: true)
            + TerminalNavigationGrids.paneTiles(pane, isZoomed: true, canMove: false)
    }

    private static func pane(renameField: TerminalRenameField?) -> TerminalNavigationPane {
        TerminalNavigationPane(id: UUID(), title: "vim", detail: "", isCurrent: true, renameField: renameField, index: 1)
    }

    /// The rename alert saves only a name tmux takes, trimmed as it saves it: not empty or blank, and no newline or
    /// other control character.
    func testTheRenameAlertTakesOnlyANameTmuxTakes() {
        XCTAssertTrue(TerminalRenameField.accepts("logs"))
        XCTAssertTrue(TerminalRenameField.accepts("  build #2  "))
        XCTAssertEqual(TerminalRenameField.trimmed("  build #2  "), "build #2")
        XCTAssertFalse(TerminalRenameField.accepts(""))
        XCTAssertFalse(TerminalRenameField.accepts("   "))
        XCTAssertFalse(TerminalRenameField.accepts("two\nlines"))
        XCTAssertFalse(TerminalRenameField.accepts("bell\u{07}"))
    }

    /// The selection sheets' rename alert, which a long press opens, takes what the menu's does: Save stays off for
    /// a name tmux wouldn't take, and what it saves is trimmed.
    func testTheSheetsRenameAlertTakesWhatTheMenusDoes() {
        var saved: [String] = []
        let prompt = TerminalRenamePrompt(title: "Rename Pane", placeholder: "Pane name") { saved.append($0) }
        XCTAssertFalse(prompt.canSave(""))
        XCTAssertFalse(prompt.canSave("   "))
        XCTAssertFalse(prompt.canSave("two\nlines"))
        XCTAssertTrue(prompt.canSave("  logs  "))

        prompt.commit("two\nlines")
        prompt.commit("")
        prompt.commit("  logs  ")
        XCTAssertEqual(saved, ["logs"])
    }
}

