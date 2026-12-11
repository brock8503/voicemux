import XCTest

@testable import VoiceMux

final class ShortcutPaletteSourceTests: XCTestCase {
    private let serverID = UUID()

    private func starters() -> ShortcutStoreSnapshot {
        ShortcutStoreSnapshot(
            installedStarterIDs: Set(StarterShortcuts.all.map(\.id)),
            shortcuts: StarterShortcuts.all.map { $0.makeShortcut() }
        )
    }

    private func config(_ options: [String: String]) -> TmuxSessionConfig {
        TmuxSessionConfig(serverID: serverID, config: TmuxVoiceMuxConfig.parse(options))
    }

    private let aliases = [
        "@voicemux-alias-compact": #"label=/compact hint="Compact" send="/compact{Enter}""#,
        "@voicemux-alias-review": #"label=review send="/review{Enter}""#,
    ]

    func testTmuxCollectionsComeAfterFavoritesAndHideUntouchedStarters() {
        var options = aliases
        options["@voicemux-collection-claude"] = #"title=Claude items="@compact @review""#
        let source = ShortcutPaletteSource(snapshot: starters(), tmux: config(options))

        XCTAssertEqual(source.tabs.prefix(2), [.store(.favorites), .tmux("claude")])
        XCTAssertFalse(source.tabs.contains(.store(.collection(.shell))), "untouched starter collections go")
        XCTAssertEqual(source.aliases(in: source.tmuxCollections[0]).map(\.name), ["compact", "review"])
        XCTAssertEqual(source.title(of: .tmux("claude")), "Claude")
    }

    /// The palette's tiles are keyed by alias name, so a collection naming an alias twice shows it once.
    func testACollectionShowsEachAliasOnce() {
        var options = aliases
        options["@voicemux-collection-claude"] = #"title=Claude items="@compact @review @compact""#
        let source = ShortcutPaletteSource(snapshot: starters(), tmux: config(options))
        XCTAssertEqual(source.aliases(in: source.tmuxCollections[0]).map(\.name), ["compact", "review"])
    }

    func testNoConfigShowsTheStoresTabs() {
        let snapshot = starters()
        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: nil)
        XCTAssertEqual(source.tabs, snapshot.visiblePaletteTabs.map { .store($0) })
        XCTAssertEqual(source.shortcuts(in: .shell), snapshot.visibleShortcuts(in: .shell))
    }

    func testACollectionWithNothingToShowHasNoTab() {
        var options = aliases
        options["@voicemux-menu-git"] = "label=git items=@review"
        options["@voicemux-collection-menus"] = "title=Menus items=@git"
        options["@voicemux-collection-real"] = "title=Real items=@review"
        let source = ShortcutPaletteSource(snapshot: starters(), tmux: config(options))
        XCTAssertEqual(source.tmuxCollections.map(\.id), ["real"])
        XCTAssertFalse(source.tabs.contains(.tmux("menus")))
    }

    func testStartersOffHidesThemWithoutCollections() {
        var options = aliases
        options["@voicemux-starter-shortcuts"] = "off"
        let source = ShortcutPaletteSource(snapshot: starters(), tmux: config(options))
        XCTAssertEqual(source.shortcuts(in: .shell), [])
        XCTAssertFalse(source.tabs.contains(.store(.collection(.shell))))
    }

    func testTmuxFavoritesArePerServer() throws {
        var snapshot = starters()
        let tmux = config(aliases)
        let compact = try XCTUnwrap(tmux.config.aliases["compact"])
        snapshot.setTmuxFavorite(true, key: ShortcutPaletteSource.favoriteKey(serverID: serverID, alias: "compact"))
        snapshot.setTmuxFavorite(true, key: ShortcutPaletteSource.favoriteKey(serverID: UUID(), alias: "review"))

        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: tmux)
        XCTAssertEqual(source.favoriteAliases.map(\.name), ["compact"], "another server's favourite isn't this one's")
        XCTAssertTrue(source.isFavorite(compact))

        snapshot.setTmuxFavorite(false, key: ShortcutPaletteSource.favoriteKey(serverID: serverID, alias: "compact"))
        XCTAssertEqual(ShortcutPaletteSource(snapshot: snapshot, tmux: tmux).favoriteAliases, [])
    }

    private func key(_ alias: String, server: UUID? = nil) -> String {
        ShortcutPaletteSource.favoriteKey(serverID: server ?? serverID, alias: alias)
    }

    /// A hidden alias leaves its collection's tab and Favorites, but Settings still lists it, to show again.
    func testHiddenAliasLeavesItsTabAndFavorites() throws {
        var options = aliases
        options["@voicemux-collection-claude"] = #"title=Claude items="@compact @review""#
        let tmux = config(options)
        var snapshot = starters()
        snapshot.setTmuxFavorite(true, key: key("compact"))
        snapshot.setTmuxFavorite(true, key: key("review"))
        snapshot.setTmuxHidden(true, key: key("compact"))

        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: tmux)
        let compact = try XCTUnwrap(tmux.config.aliases["compact"])
        let claude = try XCTUnwrap(source.collection("claude"))
        XCTAssertTrue(source.isHidden(compact))
        XCTAssertEqual(source.aliases(in: claude).map(\.name), ["review"])
        XCTAssertEqual(source.favoriteAliases.map(\.name), ["review"])
        XCTAssertEqual(source.allAliases(in: claude).map(\.name), ["compact", "review"])

        snapshot.setTmuxHidden(false, key: key("compact"))
        let shown = ShortcutPaletteSource(snapshot: snapshot, tmux: tmux)
        XCTAssertFalse(shown.isHidden(compact))
        XCTAssertEqual(shown.aliases(in: claude).map(\.name), ["compact", "review"])
        XCTAssertEqual(shown.favoriteAliases.map(\.name), ["compact", "review"])
    }

    /// A collection whose aliases are all hidden has no tab, but stays in Settings' list of the server's collections.
    func testAllHiddenCollectionHasNoTab() {
        var options = aliases
        options["@voicemux-collection-claude"] = #"title=Claude items="@compact @review""#
        options["@voicemux-collection-one"] = "title=One items=@review"
        var snapshot = starters()
        snapshot.setTmuxHidden(true, key: key("review"))

        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: config(options))
        XCTAssertEqual(source.tmuxCollections.map(\.id), ["claude"])
        XCTAssertFalse(source.tabs.contains(.tmux("one")))
        XCTAssertEqual(source.allTmuxCollections.map(\.id), ["claude", "one"])
    }

    func testAnotherServersHiddenKeyHasNoEffect() {
        var options = aliases
        options["@voicemux-collection-claude"] = #"title=Claude items="@compact @review""#
        var snapshot = starters()
        snapshot.setTmuxHidden(true, key: key("compact", server: UUID()))

        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: config(options))
        XCTAssertEqual(source.aliases(in: source.tmuxCollections[0]).map(\.name), ["compact", "review"])
    }

    func testSettingHiddenTwiceKeepsOneKey() {
        var snapshot = starters()
        snapshot.setTmuxHidden(true, key: key("compact"))
        snapshot.setTmuxHidden(true, key: key("compact"))
        XCTAssertEqual(snapshot.tmuxHiddenKeys, [key("compact")])
        snapshot.setTmuxHidden(false, key: key("compact"))
        XCTAssertEqual(snapshot.tmuxHiddenKeys, [])
    }

    func testTmuxHiddenKeysDecodeFromAnOlderStore() throws {
        var snapshot = starters()
        snapshot.tmuxHiddenKeys = ["server:compact"]
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(ShortcutStoreSnapshot.self, from: data).tmuxHiddenKeys, ["server:compact"])

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "tmuxHiddenKeys")
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(ShortcutStoreSnapshot.self, from: old).tmuxHiddenKeys, [])
    }

    func testAliasCountSaysHowManyAreHidden() {
        XCTAssertEqual(ShortcutsSettingsView.aliasCount(total: 1, hidden: 0), "1 alias")
        XCTAssertEqual(ShortcutsSettingsView.aliasCount(total: 4, hidden: 0), "4 aliases")
        XCTAssertEqual(ShortcutsSettingsView.aliasCount(total: 4, hidden: 1), "3 aliases, 1 hidden")
        XCTAssertEqual(ShortcutsSettingsView.aliasCount(total: 2, hidden: 1), "1 alias, 1 hidden")
        XCTAssertEqual(ShortcutsSettingsView.aliasCount(total: 2, hidden: 2), "0 aliases, 2 hidden")
    }
}

final class TmuxCollectionDuplicateTests: XCTestCase {
    func testStepsThatFitAShortcut() {
        XCTAssertEqual(ShortcutSequence(aliasSteps: [.text("ls")]), .text("ls", submit: false))
        XCTAssertEqual(ShortcutSequence(aliasSteps: [.text("/compact"), .key(.enter, [])]), .text("/compact", submit: true))
        XCTAssertEqual(ShortcutSequence(aliasSteps: [.control("c")]), .control("c"))
        XCTAssertEqual(ShortcutSequence(aliasSteps: [.key(.tab, .shift)]), .key(.tab, modifiers: .shift))
        XCTAssertNil(ShortcutSequence(aliasSteps: []))
        XCTAssertNil(ShortcutSequence(aliasSteps: [.text("a"), .key(.tab, [])]))
        XCTAssertNil(ShortcutSequence(aliasSteps: [.text("a"), .key(.enter, []), .text("b")]))
    }

    func testDuplicatingCopiesWhatFitsToADeviceCollection() throws {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": #"label=/compact hint=Compact send="/compact{Enter}""#,
            "@voicemux-alias-ultra": "label=think insert=ultrathink",
            "@voicemux-alias-two": #"label=two send="a{Tab}b""#,
            "@voicemux-collection-claude": #"title=Claude items="@compact @ultra @two""#,
        ])
        let tmux = TmuxSessionConfig(serverID: UUID(), config: config)
        var snapshot = ShortcutStoreSnapshot()
        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: tmux)
        let collection = try XCTUnwrap(source.tmuxCollections.first)

        let result = snapshot.duplicate(collection, aliases: source.aliases(in: collection))

        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped, 2)
        let copy = try XCTUnwrap(snapshot.collections.last)
        XCTAssertEqual(copy.title, "Claude")
        let shortcuts = snapshot.visibleShortcuts(in: copy.id)
        XCTAssertEqual(shortcuts.map(\.title), ["/compact"])
        XCTAssertEqual(shortcuts.first?.hint, "Compact")
        XCTAssertEqual(shortcuts.first?.sequence, .text("/compact", submit: true))
    }

    /// An alias hidden from the palette is copied hidden, so the copy's tab shows what the server's did.
    func testDuplicatingKeepsAHiddenAliasHidden() throws {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": #"label=/compact send="/compact{Enter}""#,
            "@voicemux-alias-review": #"label=review send="/review{Enter}""#,
            "@voicemux-collection-claude": #"title=Claude items="@compact @review""#,
        ])
        let serverID = UUID()
        var snapshot = ShortcutStoreSnapshot()
        snapshot.setTmuxHidden(true, key: ShortcutPaletteSource.favoriteKey(serverID: serverID, alias: "review"))
        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: TmuxSessionConfig(serverID: serverID, config: config))
        let collection = try XCTUnwrap(source.allTmuxCollections.first)

        let result = snapshot.duplicate(
            collection, aliases: source.allAliases(in: collection), hiddenNames: source.hiddenAliasNames
        )

        XCTAssertEqual(result.added, 2)
        let copy = try XCTUnwrap(snapshot.collections.last)
        XCTAssertEqual(snapshot.shortcuts(in: copy.id).map(\.title), ["/compact", "review"])
        XCTAssertEqual(snapshot.visibleShortcuts(in: copy.id).map(\.title), ["/compact"])
    }

    func testNothingCopyableMakesNoCollectionAndSaysSo() throws {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-ultra": "label=think insert=ultrathink",
            "@voicemux-alias-two": #"label=two send="a{Tab}b""#,
            "@voicemux-collection-claude": #"title=Claude items="@ultra @two""#,
        ])
        let tmux = TmuxSessionConfig(serverID: UUID(), config: config)
        var snapshot = ShortcutStoreSnapshot()
        let before = snapshot.collections
        let source = ShortcutPaletteSource(snapshot: snapshot, tmux: tmux)
        let collection = try XCTUnwrap(source.tmuxCollections.first)

        let result = snapshot.duplicate(collection, aliases: source.aliases(in: collection))

        XCTAssertEqual(result.added, 0)
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(snapshot.collections, before, "no empty copy is made")
        XCTAssertEqual(
            ShortcutsSettingsView.duplicateNote(title: "Claude", result: result),
            "Nothing in Claude could be copied: each alias is an insert, or more than one step."
        )
    }
}
