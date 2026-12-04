import XCTest

@testable import VoiceMux

/// `@voicemux-menu-<name>`: a dropdown of the server's aliases, which a toolbar, composer list or collection
/// shows as one item.
final class TmuxVoiceMuxConfigMenuTests: XCTestCase {
    private let aliases = [
        "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
        "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        "@voicemux-alias-log": #"label=log send="git log{Enter}""#,
        "@voicemux-alias-star": "label=star symbol=star send=s",
        "@voicemux-alias-moon": "label=moon symbol=moon send=m",
    ]

    private func parse(_ options: [String: String]) -> TmuxVoiceMuxConfig {
        TmuxVoiceMuxConfig.parse(aliases.merging(options) { _, new in new })
    }

    private func codes(_ config: TmuxVoiceMuxConfig) -> Set<String> {
        Set(config.problems.map { "\($0.option) \($0.code.rawValue)" })
    }

    private func entries(_ config: TmuxVoiceMuxConfig, _ menu: String) -> [String]? {
        config.menus[menu]?.entries.map { entry in
            switch entry {
            case .alias(let alias): alias.name
            case .divider: "-"
            }
        }
    }

    func testMenuParsesEntriesAndDividers() {
        let config = parse(["@voicemux-menu-git": #"label=git symbol=arrow.branch items="@status @diff - @log""#])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(
            config.menus["git"],
            TmuxMenu(
                name: "git", label: "git", symbol: "arrow.branch",
                entries: [
                    .alias(config.aliases["status"]!), .alias(config.aliases["diff"]!), .divider,
                    .alias(config.aliases["log"]!),
                ]
            )
        )
        XCTAssertEqual(config.menus["git"]?.showsIcons, false, "no entry has a symbol")
    }

    /// A divider only sits between entries: one at either end, or next to another, would draw as a stray line.
    func testDividersAtTheEndsOrInARowCollapse() {
        let config = parse(["@voicemux-menu-git": #"label=git items="- @status - - @diff -""#])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(entries(config, "git"), ["status", "-", "diff"])
    }

    func testMenuMax12() {
        let twelve = "@status @status @status @status @status @status - @diff @diff @diff @diff @diff"
        let atLimit = parse(["@voicemux-menu-m": "label=m items=\"\(twelve)\""])
        XCTAssertEqual(atLimit.problems, [])
        XCTAssertEqual(atLimit.menus["m"]?.entries.count, 12)

        let over = parse(["@voicemux-menu-m": "label=m items=\"\(twelve) @log\""])
        XCTAssertEqual(codes(over), ["@voicemux-menu-m too-many"])
        XCTAssertEqual(over.menus["m"]?.entries.count, 12, "the first 12 are kept")
        XCTAssertFalse(entries(over, "m")?.contains("log") ?? true, "the 13th is not")
    }

    func testMenuUnknownAlias() {
        let config = parse([
            "@voicemux-menu-m": #"label=m items="@status @nope @diff""#,
            "@voicemux-menu-outer": #"label=o items="@status @m""#,
        ])
        XCTAssertEqual(codes(config), ["@voicemux-menu-m unknown-reference", "@voicemux-menu-outer unknown-reference"])
        XCTAssertEqual(entries(config, "m"), ["status", "diff"], "a bad entry is left out; the menu stays")
        XCTAssertEqual(entries(config, "outer"), ["status"], "a menu holds aliases, not menus")
    }

    /// An alias that is defined but refused is left out of the menu without a problem of the menu's own; a menu
    /// left with no alias at all is not shown.
    func testRefusedAliasIsLeftOutQuietly() {
        let config = parse([
            "@voicemux-alias-bad": "label=bad symbol=moon",
            "@voicemux-menu-m": #"label=m items="@status @bad""#,
            "@voicemux-menu-empty": #"label=e items="@bad - @bad""#,
        ])
        XCTAssertEqual(codes(config), ["@voicemux-alias-bad missing-field"])
        XCTAssertEqual(entries(config, "m"), ["status"])
        XCTAssertNil(config.menus["empty"])
    }

    func testMenuWithAProblemOfItsOwnIsDropped() {
        let config = parse([
            "@voicemux-menu-nolabel": "items=@status",
            "@voicemux-menu-long": "label=12345678901234567 items=@status",
            "@voicemux-menu-control": "label=\"m\u{1}\" items=@status",
            "@voicemux-menu-noitems": "label=m",
            "@voicemux-menu-field": "label=m items=@status send=x",
            "@voicemux-menu-key": #"label=m items="@status esc""#,
        ])
        XCTAssertEqual(codes(config), [
            "@voicemux-menu-nolabel missing-field", "@voicemux-menu-long too-long",
            "@voicemux-menu-control bad-grammar", "@voicemux-menu-noitems missing-field",
            "@voicemux-menu-field bad-grammar", "@voicemux-menu-key bad-grammar",
        ])
        XCTAssertEqual(Set(config.menus.keys), ["key"], "only a bad entry leaves the menu standing")
    }

    func testNewerSchemaSkipsUnknownKeys() {
        let config = parse(["@voicemux-schema": "3", "@voicemux-menu-m": "label=m items=@status style=compact"])
        XCTAssertEqual(codes(config), ["@voicemux-schema newer-schema"])
        XCTAssertEqual(entries(config, "m"), ["status"])
    }

    func testMenuAliasNameClash() {
        let config = parse([
            "@voicemux-alias-git": "label=git send=git",
            "@voicemux-menu-git": #"label=git items="@status @diff""#,
            "@voicemux-toolbar-default": "@git",
        ])
        XCTAssertEqual(codes(config), ["@voicemux-menu-git name-clash"])
        XCTAssertNil(config.menus["git"])
        let items = InputSurfaceResolver.items(
            kind: .toolbar, profile: nil, config: config, settings: .default, shortcuts: []
        )
        XCTAssertEqual(items.map(\.action), [.alias(config.aliases["git"]!)], "the alias wins")
    }

    func testMixedIconsReportedAndHidden() {
        let mixed = parse(["@voicemux-menu-m": #"label=m items="@star - @status""#])
        XCTAssertEqual(codes(mixed), ["@voicemux-menu-m mixed-menu-icons"])
        XCTAssertEqual(entries(mixed, "m"), ["star", "-", "status"], "the menu still shows")
        XCTAssertEqual(mixed.menus["m"]?.showsIcons, false, "with text labels only")

        let all = parse(["@voicemux-menu-m": #"label=m items="@star - @moon""#])
        XCTAssertEqual(all.problems, [])
        XCTAssertEqual(all.menus["m"]?.showsIcons, true)

        // A refused alias doesn't count either way.
        let refused = parse([
            "@voicemux-alias-bad": "label=bad send=\"oops",
            "@voicemux-menu-m": #"label=m items="@star @bad""#,
        ])
        XCTAssertEqual(codes(refused), ["@voicemux-alias-bad bad-grammar"])
        XCTAssertEqual(refused.menus["m"]?.showsIcons, true)
    }

    /// 32 menus; the ones past the limit are the last by name.
    func testMenuLimit() {
        var options: [String: String] = [:]
        for index in 1...33 { options[String(format: "@voicemux-menu-m%02d", index)] = "label=m items=@status" }
        let config = parse(options)
        XCTAssertEqual(codes(config), ["@voicemux-menu-m33 too-many"])
        XCTAssertEqual(config.menus.count, 32)
        XCTAssertNil(config.menus["m33"])
    }

    func testMenuResolvesInList() {
        let config = parse([
            "@voicemux-menu-git": #"label=git items="@status @diff""#,
            "@voicemux-toolbar-default": "esc @git=vcs",
            "@voicemux-composer-default": "@git",
            "@voicemux-collection-c": #"title=C items="@git @status""#,
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.toolbars["default"], [.key(.escape, label: nil), .reference("git", label: "vcs")])
        XCTAssertEqual(config.composers["default"], [.reference("git", label: nil)])
        XCTAssertEqual(config.collections.first?.items, [.reference("git", label: nil), .reference("status", label: nil)])

        let menu = config.menus["git"]!
        let toolbar = InputSurfaceResolver.items(
            kind: .toolbar, profile: nil, config: config, settings: .default, shortcuts: []
        )
        XCTAssertEqual(toolbar.map(\.id), ["key.escape.0", "menu.git.1"])
        XCTAssertEqual(toolbar.last?.action, .menu(menu))
        XCTAssertEqual(toolbar.last?.label, "vcs", "the list's own label wins")
        let composer = InputSurfaceResolver.items(
            kind: .composer, profile: nil, config: config, settings: .default, shortcuts: []
        )
        XCTAssertEqual(composer.map(\.label), ["git"])
    }

    /// Tapping an entry runs it as an alias item of the toolbar, through the same path as the toolbar's own.
    func testEntryRunsAsAnAliasItem() {
        let config = parse(["@voicemux-menu-git": #"label=git items="@status - @diff""#])
        let menu = InputSurfaceItem(
            id: "menu.git.3", label: "git", symbol: nil, origin: .tmux, action: .menu(config.menus["git"]!)
        )
        let entry = menu.menuEntryItem(config.aliases["diff"]!, at: 2)
        XCTAssertEqual(entry.action, .alias(config.aliases["diff"]!))
        XCTAssertEqual(entry.label, "diff")
        XCTAssertEqual(entry.origin, .tmux)
        XCTAssertEqual(entry.id, "menu.git.3.2.diff")
    }
}
