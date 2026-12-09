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

    // MARK: The window and layout grids

    func testWindowTilesInOrder() {
        let tiles = TerminalNavigationGrids.windowTiles(Self.window())
        XCTAssertEqual(tiles.map(\.title), ["Go to", "Rename", "Split Right", "Split Down", "Layout", "Move", "Close"])
        XCTAssertEqual(tiles.map(\.action), [.goTo, .rename, .splitRight, .splitDown, .layout, .move, .close])
        XCTAssertEqual(
            tiles.map(\.identifier),
            ["open", "rename", "split-right", "split-down", "layout", "move", "close"]
                .map { "terminal.navigation.window-action.\($0)" }
        )
        XCTAssertEqual(tiles.filter(\.isDestructive).map(\.title), ["Close"])
        XCTAssertTrue(tiles.allSatisfy(\.isEnabled), "a named, numbered window can do everything")
        XCTAssertEqual(tiles[2].systemImage, "rectangle.split.2x1")
        XCTAssertEqual(tiles[3].systemImage, "rectangle.split.1x2")
        XCTAssertEqual(tiles[4].systemImage, "rectangle.3.group")
    }

    /// VoiceOver names what a window tile acts on.
    func testWindowTilesReadTheirObject() {
        XCTAssertEqual(
            TerminalNavigationGrids.windowTiles(Self.window()).map(\.accessibilityLabel),
            ["Go to window", "Rename window", "Split window right", "Split window down", "Window layout", "Move window", "Close window"]
        )
    }

    /// A tile that can't act stays in its place, off: Rename without a rename field, Move without the window's number.
    func testWindowTilesThatCantActStayInPlaceDisabled() {
        let unnamed = TerminalNavigationGrids.windowTiles(Self.window(renameField: nil))
        XCTAssertEqual(unnamed.count, 7)
        XCTAssertFalse(unnamed[1].isEnabled, "no rename field, no Rename")
        XCTAssertTrue(unnamed[5].isEnabled)
        let unnumbered = TerminalNavigationGrids.windowTiles(Self.window(index: nil))
        XCTAssertEqual(unnumbered.count, 7)
        XCTAssertFalse(unnumbered[5].isEnabled, "no number of its own, no Move")
        XCTAssertTrue(unnumbered[1].isEnabled)
    }

    func testLayoutTilesNameTmuxsFivePresets() {
        let tiles = TerminalNavigationGrids.layoutTiles
        XCTAssertEqual(tiles.map(\.title), ["Even Across", "Even Down", "Main Top", "Main Left", "Tiled"])
        XCTAssertEqual(tiles.map(\.action), TmuxSessionController.LayoutPreset.allCases.map { .preset($0) })
        XCTAssertEqual(
            tiles.map(\.identifier),
            TmuxSessionController.LayoutPreset.allCases.map { "terminal.navigation.layout.\($0.rawValue)" }
        )
        XCTAssertEqual(tiles.map(\.accessibilityLabel), tiles.map(\.title), "a preset reads its name")
    }

    // MARK: The session grid

    func testSessionTilesInOrder() {
        let tiles = TerminalNavigationGrids.sessionTiles(Self.session(), otherClients: 1)
        XCTAssertEqual(tiles.map(\.title), ["Go to", "Rename", "New Window", "Detach Others", "Close"])
        XCTAssertEqual(tiles.map(\.action), [.goTo, .rename, .newWindow, .detachOthers, .close])
        XCTAssertEqual(
            tiles.map(\.identifier),
            ["open", "rename", "new-window", "detach-others", "close"].map { "terminal.navigation.session-action.\($0)" }
        )
        XCTAssertEqual(tiles.filter(\.isDestructive).map(\.title), ["Close"])
        XCTAssertTrue(tiles.allSatisfy(\.isEnabled), "the current session with another client can do everything")
        XCTAssertEqual(tiles[2].systemImage, "plus.square")
        XCTAssertEqual(tiles[3].systemImage, "rectangle.portrait.and.arrow.right")
    }

    /// VoiceOver names what a session tile acts on.
    func testSessionTilesReadTheirObject() {
        XCTAssertEqual(
            TerminalNavigationGrids.sessionTiles(Self.session(), otherClients: 1).map(\.accessibilityLabel),
            ["Go to session", "Rename session", "New window", "Detach other clients", "Close session"]
        )
    }

    /// The menu reaches only the session on screen, so another session offers Go to alone, its other tiles in place.
    func testSessionTilesDisableAllButGoToOffTheCurrentSession() {
        let recent = TerminalNavigationSession(id: .recent(UUID()), name: "work", isConnected: false, isCurrent: false)
        let tiles = TerminalNavigationGrids.sessionTiles(recent, otherClients: 2)
        XCTAssertEqual(tiles.count, 5)
        XCTAssertEqual(tiles.filter(\.isEnabled).map(\.action), [.goTo])
    }

    /// Detach Others is off with no other client to detach, or while their number isn't known.
    func testDetachOthersNeedsAnotherClient() {
        func detachOthers(_ count: Int?) -> Bool {
            TerminalNavigationGrids.sessionTiles(Self.session(), otherClients: count)[3].isEnabled
        }
        XCTAssertFalse(detachOthers(0))
        XCTAssertFalse(detachOthers(nil))
        XCTAssertTrue(detachOthers(1))
    }

    // MARK: The swipe

    func testSettledOffsetOpensOnALeftwardHorizontalDrag() {
        // As wide as Home's swipe actions: a 50-point circle with 10 points either side, or a 74-point column.
        if #available(iOS 26.0, *) {
            XCTAssertEqual(TerminalNavigationSwipe.editWidth, 70)
        } else {
            XCTAssertEqual(TerminalNavigationSwipe.editWidth, 74)
        }
        XCTAssertEqual(
            TerminalNavigationSwipe.settledOffset(translation: CGSize(width: -60, height: 5), wasOpen: false),
            -TerminalNavigationSwipe.editWidth
        )
        XCTAssertEqual(
            TerminalNavigationSwipe.settledOffset(translation: CGSize(width: -30, height: 0), wasOpen: false), 0,
            "too short a drag"
        )
    }

    func testSettledOffsetIgnoresAMostlyVerticalDrag() {
        XCTAssertEqual(TerminalNavigationSwipe.settledOffset(translation: CGSize(width: -60, height: -80), wasOpen: false), 0)
    }

    func testSettledOffsetClosesOnARightwardDragWhenOpen() {
        XCTAssertEqual(TerminalNavigationSwipe.settledOffset(translation: CGSize(width: 50, height: 0), wasOpen: true), 0)
        XCTAssertEqual(
            TerminalNavigationSwipe.settledOffset(translation: CGSize(width: 20, height: 0), wasOpen: true),
            -TerminalNavigationSwipe.editWidth,
            "a short drag back leaves it open"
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

    /// Every label takes two lines' height, so the icons line up; at the largest label size the icon, the gap and
    /// the two lines still fit the tile.
    func testTwoLinesOfTheLargestLabelFitUnderTheIcon() {
        let small = TerminalNavigationTile.labelHeight(pointSize: 11)
        XCTAssertGreaterThan(small, VoiceMuxFont.uiFixed(11, weight: .medium).lineHeight * 1.5, "not two lines tall")
        let largest = TerminalNavigationTile.labelHeight(pointSize: TerminalNavigationTile.maxLabelPointSize)
        XCTAssertLessThanOrEqual(24 + 2 + largest, TerminalNavigationTile.size)
    }

    private static var everyTile: [TerminalNavigationTile] {
        let pane = pane(renameField: nil)
        return TerminalNavigationGrids.paneTiles(pane, isZoomed: false, canMove: true)
            + TerminalNavigationGrids.paneTiles(pane, isZoomed: true, canMove: false)
            + TerminalNavigationGrids.windowTiles(window())
            + TerminalNavigationGrids.layoutTiles
            + TerminalNavigationGrids.sessionTiles(session(), otherClients: 1)
    }

    private static func session() -> TerminalNavigationSession {
        TerminalNavigationSession(id: .active(UUID()), name: "main", isConnected: true, isCurrent: true)
    }

    private static func window(
        renameField: TerminalRenameField? = TerminalRenameField(name: "logs", placeholder: "Window name"),
        index: Int? = 3
    ) -> TerminalNavigationWindow {
        TerminalNavigationWindow(id: UUID(), name: "logs", paneCount: 1, isCurrent: false, renameField: renameField, index: index)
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

