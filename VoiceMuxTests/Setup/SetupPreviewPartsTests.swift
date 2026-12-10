@testable import VoiceMux
import XCTest

/// The setup previews list what the terminal's toolbar, composer row and menus would, from this iPhone's settings.
@MainActor
final class SetupPreviewPartsTests: XCTestCase {
    private func settings(_ change: (inout TerminalSettings) -> Void = { _ in }) -> TerminalSettings {
        var settings = TerminalSettings.default
        change(&settings)
        return settings
    }

    private func alias(_ name: String, symbol: String?) -> TmuxAlias {
        TmuxAlias(name: name, label: name, symbol: symbol, hint: nil, action: .send([.text(name)]), sourceText: name)
    }

    func testToolbarItemsAreThisPhonesKeysInOrder() {
        let keys: [TerminalToolbarKey] = [.control, .escape, .history]
        let items = SetupPreviewRows.toolbarItems(
            settings: settings { $0.toolbarKeys = TerminalToolbarKeys(keys) }, shortcuts: []
        )
        XCTAssertEqual(items.map(\.label), keys.map(\.toolbarTitle))
    }

    func testAnEmptyComposerRowShowsHistory() {
        let items = SetupPreviewRows.composerItems(settings: settings(), shortcuts: [])
        XCTAssertEqual(items.map(\.action), [.key(.history)])
    }

    func testComposerItemsFollowTheComposerBase() {
        let items = SetupPreviewRows.composerItems(
            settings: settings { $0.composerBase = [.key(.tab), .key(.escape)] }, shortcuts: []
        )
        XCTAssertEqual(items.map(\.action), [.key(.tab), .key(.escape)])
    }

    func testHistoryRowsAreOldestFirstUnderTheHeader() {
        let header = ShellHistory.header(
            shell: .zsh, serverName: SetupPreviewRows.sampleServerName,
            limit: TerminalSettings.default.shellHistoryLimit
        )
        XCTAssertEqual(
            SetupPreviewRows.menuRows(.history(["a", "b", "c"]), settings: settings()),
            [.header(header), .entry(title: "c", symbol: nil), .entry(title: "b", symbol: nil),
             .entry(title: "a", symbol: nil)]
        )
    }

    func testHistoryHeaderFollowsTheLimit() {
        let rows = SetupPreviewRows.menuRows(.sample, settings: settings { $0.shellHistoryLimit = 30 })
        guard case .header(let header) = rows.first else { return XCTFail("no header: \(rows)") }
        XCTAssertTrue(header.hasSuffix("last 30"), header)
    }

    func testTmuxMenuRowsKeepDividersAndShowIconsOnlyWhenAllHaveThem() {
        let mixed = TmuxMenu(
            name: "m", label: "m", symbol: nil,
            entries: [.alias(alias("a", symbol: "star")), .divider, .alias(alias("b", symbol: nil))]
        )
        XCTAssertEqual(
            SetupPreviewRows.menuRows(.tmux(mixed), settings: settings()),
            [.entry(title: "a", symbol: nil), .divider, .entry(title: "b", symbol: nil)]
        )
        let all = TmuxMenu(
            name: "m", label: "m", symbol: nil,
            entries: [.alias(alias("a", symbol: "star")), .divider, .alias(alias("b", symbol: "bolt"))]
        )
        XCTAssertEqual(
            SetupPreviewRows.menuRows(.tmux(all), settings: settings()),
            [.entry(title: "a", symbol: "star"), .divider, .entry(title: "b", symbol: "bolt")]
        )
    }

    func testATmuxMenuGetsItsKeyAtTheEndOfTheToolbar() {
        let menu = TmuxMenu(name: "git", label: "git", symbol: nil, entries: [.alias(alias("a", symbol: nil))])
        let keys = SetupPreviewRows.toolbarItems(
            settings: settings { $0.toolbarKeys = TerminalToolbarKeys([.control, .history]) }, shortcuts: []
        )
        let (items, anchor) = SetupPreviewRows.menuToolbar(.tmux(menu), items: keys)
        XCTAssertEqual(items.map(\.label), keys.map(\.label) + ["git"])
        XCTAssertEqual(anchor, 2)
        // History opens from the hist key that is there, and adds none.
        let (historyItems, historyAnchor) = SetupPreviewRows.menuToolbar(.sample, items: keys)
        XCTAssertEqual(historyItems, keys)
        XCTAssertEqual(historyAnchor, 1)
    }

    func testTheToolbarKeepsTheOpenItemWhenNotAllFit() {
        // Widths 10 each, room for three with no gaps or padding: the open fifth item takes the third place.
        XCTAssertEqual(SetupPreviewRows.visibleIndices(widths: [10, 10, 10, 10, 10], room: 30, keeping: 4), [0, 1, 4])
        XCTAssertEqual(SetupPreviewRows.visibleIndices(widths: [10, 10, 10, 10, 10], room: 30, keeping: 1), [0, 1, 2])
        XCTAssertEqual(SetupPreviewRows.visibleIndices(widths: [10, 10, 10, 10, 10], room: 30, keeping: nil), [0, 1, 2])
        XCTAssertEqual(SetupPreviewRows.visibleIndices(widths: [10, 10], room: 30, keeping: 1), [0, 1])
    }

    func testMenuAnchorsOnTheHistKey() {
        let withHistory = SetupPreviewRows.toolbarItems(
            settings: settings { $0.toolbarKeys = TerminalToolbarKeys([.control, .history]) }, shortcuts: []
        )
        XCTAssertEqual(SetupPreviewRows.menuAnchorIndex(.sample, in: withHistory), 1)
        let without = SetupPreviewRows.toolbarItems(
            settings: settings { $0.toolbarKeys = TerminalToolbarKeys([.control]) }, shortcuts: []
        )
        XCTAssertNil(SetupPreviewRows.menuAnchorIndex(.sample, in: without))
    }
}
