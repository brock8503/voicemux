import XCTest

@testable import VoiceMux

final class InputSurfaceResolverTests: XCTestCase {
    private let compact = #"label=/compact send="/compact{Enter}""#
    private let review = Shortcut(
        collection: ShortcutCollectionID(rawValue: "mine"), title: "Review", sequence: .text("/review", submit: true), sortIndex: 0
    )

    private func ids(_ items: [InputSurfaceItem]) -> [String] {
        items.map(\.id)
    }

    private func settings(
        toolbarKeys: TerminalToolbarKeys = .default,
        toolbarAdditions: [String: [DeviceInputItem]] = [:],
        composerAdditions: [String: [DeviceInputItem]] = [:],
        composerBase: [DeviceInputItem] = []
    ) -> TerminalSettings {
        var settings = TerminalSettings.default
        settings.toolbarKeys = toolbarKeys
        settings.toolbarAdditions = toolbarAdditions
        settings.composerAdditions = composerAdditions
        settings.composerBase = composerBase
        return settings
    }

    func testNoConfigUsesDeviceBase() {
        let items = InputSurfaceResolver.items(
            kind: .toolbar,
            profile: "claude",
            config: nil,
            settings: settings(toolbarKeys: TerminalToolbarKeys([.escape, .enter])),
            shortcuts: []
        )
        XCTAssertEqual(ids(items), ["key.escape.0", "key.enter.1"])
        XCTAssertEqual(items.map(\.origin), [.device, .device])
        XCTAssertEqual(items.map(\.label), ["esc", "enter"])
        XCTAssertEqual(items.first?.action, .key(.escape))
    }

    func testAnyTmuxToolbarReplacesDeviceBase() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-claude": "esc"])
        let withAdditions = InputSurfaceResolver.items(
            kind: .toolbar,
            profile: nil,
            config: config,
            settings: settings(toolbarKeys: TerminalToolbarKeys([.enter]), toolbarAdditions: ["*": [.key(.tab)]]),
            shortcuts: []
        )
        XCTAssertEqual(ids(withAdditions), ["key.tab.0"])

        let empty = InputSurfaceResolver.items(
            kind: .toolbar,
            profile: nil,
            config: config,
            settings: settings(toolbarKeys: TerminalToolbarKeys([.enter])),
            shortcuts: []
        )
        XCTAssertEqual(empty.map(\.action), TerminalToolbarKeys.default.values.map { .key($0) })
        XCTAssertEqual(Set(empty.map(\.origin)), [.builtIn])
    }

    func testProfileFallsBackToDefault() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-toolbar-default": "esc",
            "@voicemux-toolbar-claude": "tab",
        ])
        let vim = InputSurfaceResolver.items(kind: .toolbar, profile: "vim", config: config, settings: settings(), shortcuts: [])
        XCTAssertEqual(ids(vim), ["key.escape.0"])
        XCTAssertEqual(vim.map(\.origin), [.tmux])
        let claude = InputSurfaceResolver.items(
            kind: .toolbar, profile: "claude", config: config, settings: settings(), shortcuts: []
        )
        XCTAssertEqual(ids(claude), ["key.tab.0"])
    }

    func testDeviceAdditionsAppendAfterTmux() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": compact,
            "@voicemux-toolbar-claude": "@compact",
        ])
        let items = InputSurfaceResolver.items(
            kind: .toolbar,
            profile: "claude",
            config: config,
            settings: settings(toolbarAdditions: [
                "*": [.key(.enter)],
                "claude": [.shortcut(review.id), .shortcut(UUID())],
                "vim": [.key(.home)],
            ]),
            shortcuts: [review]
        )
        XCTAssertEqual(ids(items), ["alias.compact.0", "shortcut.\(review.id.uuidString).1", "key.enter.2"])
        XCTAssertEqual(items.map(\.origin), [.tmux, .device, .device])
        XCTAssertEqual(items[1].action, .shortcut(review))
    }

    func testIdsAreUniqueWhenAnItemRepeats() {
        let twice = settings(
            toolbarAdditions: ["claude": [.shortcut(review.id)], "*": [.shortcut(review.id), .key(.tab)]],
            composerAdditions: ["*": [.shortcut(review.id)]],
            composerBase: [.shortcut(review.id), .key(.tab), .key(.tab)]
        )
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": compact,
            "@voicemux-toolbar-claude": "esc esc @compact @compact tab",
        ])
        let lists = [
            InputSurfaceResolver.items(kind: .toolbar, profile: "claude", config: config, settings: twice, shortcuts: [review]),
            InputSurfaceResolver.items(kind: .composer, profile: "claude", config: nil, settings: twice, shortcuts: [review]),
        ]
        for items in lists {
            XCTAssertEqual(Set(ids(items)).count, items.count, "\(ids(items))")
        }
        XCTAssertEqual(lists[1].filter { $0.action == .shortcut(review) }.count, 2)
        XCTAssertEqual(ids(lists[1]), ids(InputSurfaceResolver.items(
            kind: .composer, profile: "claude", config: nil, settings: twice, shortcuts: [review]
        )))
    }

    func testLabelPrecedence() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": #"label=/compact symbol=sparkles send="/compact{Enter}""#,
            "@voicemux-toolbar-default": "@compact=cmp @compact esc=⎋ esc",
        ])
        let items = InputSurfaceResolver.items(
            kind: .toolbar,
            profile: nil,
            config: config,
            settings: settings(toolbarAdditions: ["*": [.shortcut(review.id)]]),
            shortcuts: [review]
        )
        XCTAssertEqual(items.map(\.label), ["cmp", "/compact", "⎋", "esc", "Review"])
        XCTAssertEqual(items.map(\.symbol), ["sparkles", "sparkles", nil, nil, nil])
        XCTAssertEqual(ids(items).prefix(4), ["alias.compact.0", "alias.compact.1", "key.escape.2", "key.escape.3"])
    }

    /// A composer row nobody set holds shell history; one the server sets to nothing for the app stays empty.
    func testComposerHoldsShellHistoryUnlessTheServerEmptiesIt() {
        XCTAssertEqual(
            InputSurfaceResolver.items(kind: .composer, profile: "claude", config: nil, settings: settings(), shortcuts: [])
                .map(\.action),
            [.key(.history)]
        )
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-composer-claude": ""])
        XCTAssertEqual(
            InputSurfaceResolver.items(
                kind: .composer,
                profile: "claude",
                config: config,
                settings: settings(composerBase: [.key(.escape)]),
                shortcuts: []
            ),
            []
        )
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(
                kind: .composer, profile: "claude", config: nil, settings: settings(composerBase: [.key(.escape)]), shortcuts: []
            )),
            ["key.escape.0"]
        )
    }

    func testDeviceAdditionsSurviveAnOlderSettingsFile() throws {
        let old = try JSONEncoder().encode(TerminalSettings.default)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        object.removeValue(forKey: "toolbarAdditions")
        object.removeValue(forKey: "composerAdditions")
        object.removeValue(forKey: "composerBase")
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.toolbarAdditions, [:])
        XCTAssertEqual(decoded.composerBase, [])

        var changed = TerminalSettings.default
        changed.toolbarAdditions = ["claude": [.key(.tab), .shortcut(review.id)]]
        changed.composerBase = [.key(.escape)]
        let roundTrip = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(roundTrip.toolbarAdditions, changed.toolbarAdditions)
        XCTAssertEqual(roundTrip.composerBase, changed.composerBase)
    }

    func testSettingsProfilesListDefaultThenTmuxThenDeviceAdditions() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-toolbar-vim": "esc",
            "@voicemux-toolbar-claude": "tab",
            "@voicemux-composer-node": "enter",
        ])
        let device = settings(toolbarAdditions: [
            "zsh": [.key(.tab)], "claude": [.key(.enter)], "*": [.key(.home)], "empty": [],
        ])
        XCTAssertEqual(
            InputSurfaceResolver.settingsProfiles(kind: .toolbar, config: config, settings: device),
            ["default", "claude", "vim", "zsh"]
        )
        XCTAssertEqual(
            InputSurfaceResolver.settingsProfiles(kind: .composer, config: config, settings: device),
            ["default", "node"]
        )
        XCTAssertEqual(InputSurfaceResolver.settingsProfiles(kind: .toolbar, config: nil, settings: settings()), ["default"])
    }

    func testTmuxItemsOfAProfileFallBackToDefaultAndLeaveOutTheDevicesItems() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-default": "esc @c", "@voicemux-alias-c": compact])
        let device = settings(toolbarAdditions: ["default": [.key(.tab)], "*": [.key(.home)]])
        let items = InputSurfaceResolver.tmuxItems(kind: .toolbar, profile: "zsh", config: config, settings: device)
        XCTAssertEqual(items.map(\.label), ["esc", "/compact"])
        XCTAssertEqual(Set(items.map(\.origin)), [.tmux])
        XCTAssertEqual(InputSurfaceResolver.tmuxItems(kind: .toolbar, profile: "default", config: nil, settings: device), [])
    }

    /// Spec section 4, step 1: an app the server has no list for uses `default`, this device's additions too.
    func testAnAppWithoutItsOwnListTakesDefaultsAdditions() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-default": "esc", "@voicemux-toolbar-claude": "enter"])
        let device = settings(toolbarAdditions: ["default": [.key(.tab)], "claude": [.key(.home)]])
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "zsh", config: config, settings: device, shortcuts: [])),
            ["key.escape.0", "key.tab.1"]
        )
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "claude", config: config, settings: device, shortcuts: [])),
            ["key.enter.0", "key.home.1"]
        )
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "zsh", config: nil, settings: device, shortcuts: [])),
            TerminalToolbarKeys.default.values.enumerated().map { "key.\($0.element.rawValue).\($0.offset)" }
                + ["key.tab.\(TerminalToolbarKeys.default.count)"]
        )
    }

    /// An app this device adds items for keeps them even when the server has no list for it: the base list falls
    /// back to tmux's `default` (or this device's), and the app's own additions follow, not `default`'s.
    func testAnAppWithItsOwnDeviceAdditionsKeepsThem() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-default": "esc"])
        let device = settings(
            toolbarKeys: TerminalToolbarKeys([.enter]),
            toolbarAdditions: ["default": [.key(.tab)], "vim": [.key(.home)], "*": [.key(.end)]]
        )
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "vim", config: config, settings: device, shortcuts: [])),
            ["key.escape.0", "key.home.1", "key.end.2"]
        )
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "vim", config: nil, settings: device, shortcuts: [])),
            ["key.enter.0", "key.home.1", "key.end.2"]
        )
        // No vim list and no vim additions: default's additions, then every app's.
        XCTAssertEqual(
            ids(InputSurfaceResolver.items(kind: .toolbar, profile: "zsh", config: nil, settings: device, shortcuts: [])),
            ["key.enter.0", "key.tab.1", "key.end.2"]
        )
    }
}
