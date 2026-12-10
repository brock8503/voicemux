@testable import VoiceMux
import XCTest

/// The setup wizard's look and key controls: what their chips show, and which writes an edit makes.
@MainActor
final class SetupLookControlsTests: XCTestCase {
    func testKeyChipsListCurrentKeysThenMissingDefaults() {
        let chips = SetupLookRules.keyChips(TerminalToolbarKeys([.escape, .home]))
        let missing = TerminalToolbarKeys.default.values.filter { $0 != .escape }
        XCTAssertEqual(chips.map { $0.key }, [.escape, .home] + missing)
        XCTAssertEqual(chips.map { $0.isOn }, [true, true] + missing.map { _ in false })
    }

    func testTheLastKeyCannotBeRemoved() {
        let keys = TerminalToolbarKeys([.escape])
        XCTAssertFalse(SetupLookRules.canRemove(.escape, from: keys))
        XCTAssertEqual(SetupLookRules.toggling(.escape, in: keys), keys)
    }

    func testTogglingAddsAndRemoves() {
        let keys = TerminalToolbarKeys([.escape, .tab])
        XCTAssertEqual(SetupLookRules.toggling(.home, in: keys).values, [.escape, .tab, .home])
        XCTAssertEqual(SetupLookRules.toggling(.escape, in: keys).values, [.tab])
        XCTAssertTrue(SetupLookRules.canRemove(.escape, from: keys))
    }

    func testComposerChipsToggleTheComposerBase() {
        // An empty row shows history, so its chip is on and adding a key keeps it.
        XCTAssertTrue(SetupLookRules.composerChipIsOn(.history, in: []))
        XCTAssertEqual(SetupLookRules.togglingComposer(.tab, in: []), [.key(.history), .key(.tab)])
        XCTAssertEqual(SetupLookRules.togglingComposer(.tab, in: [.key(.history), .key(.tab)]), [.key(.history)])
        // The only item left can't go: the row would show history anyway.
        XCTAssertFalse(SetupLookRules.canRemoveComposer(.history, from: []))
        XCTAssertEqual(SetupLookRules.togglingComposer(.history, in: []), [])
        // Taking out the last key leaves the row to history again.
        XCTAssertEqual(SetupLookRules.togglingComposer(.tab, in: [.key(.tab)]), [])
        // Shortcuts in the row stay where they are.
        let shortcut = DeviceInputItem.shortcut(UUID())
        XCTAssertEqual(
            SetupLookRules.togglingComposer(.tab, in: [shortcut, .key(.tab), .key(.escape)]),
            [shortcut, .key(.escape)]
        )
        XCTAssertEqual(SetupLookRules.togglingComposer(.escape, in: [shortcut]), [shortcut, .key(.escape)])
    }

    func testFontSizeDefaultAndExplicitRoundTrip() {
        XCTAssertEqual(SetupLookRules.fontSizeLabel(nil), "FONT SIZE · DEFAULT")
        XCTAssertEqual(SetupLookRules.fontSizeLabel(13), "FONT SIZE · 13 PT")

        let writer = FakeSetupSettingsWriter()
        SetupLookEdits.setFontSize(13, writer: writer)
        XCTAssertEqual(writer.setupShownSettings.fontSize, 13)
        SetupLookEdits.chooseDefaultFontSize(writer: writer)
        XCTAssertNil(writer.setupShownSettings.fontSize)
        XCTAssertEqual(writer.followed, [])
    }

    func testLookSummary() {
        var settings = TerminalSettings.default
        settings.theme = .dracula
        settings.fontSize = nil
        XCTAssertEqual(SetupLookRules.lookSummary(settings), "Dracula, default size")
        settings.theme = .voicemuxLight
        settings.fontSize = 13
        XCTAssertEqual(SetupLookRules.lookSummary(settings), "Catppuccin Latte, 13 pt")
    }

    func testThemeChoiceWinsOverTheServersTmuxTheme() {
        let writer = FakeSetupSettingsWriter()
        writer.setupTmuxSets = [.theme, .fontSize]

        SetupLookEdits.chooseTheme(.voicemuxLight, writer: writer)
        SetupLookEdits.setFontSize(14, writer: writer)
        XCTAssertEqual(writer.pinned, [.theme, .fontSize])
        XCTAssertEqual(writer.setupShownSettings.theme, .voicemuxLight)
        XCTAssertEqual(writer.setupShownSettings.fontSize, 14)

        SetupLookEdits.toggleKey(.home, writer: writer)
        SetupLookEdits.toggleComposer(.tab, writer: writer)
        SetupLookEdits.setHistoryLimit(80, writer: writer)
        XCTAssertEqual(writer.pinned, [.theme, .fontSize])
        XCTAssertEqual(writer.deviceOnly, ["toolbarKeys", "composerRow", "historyLimit"])
        XCTAssertEqual(writer.setupShownSettings.shellHistoryLimit, 80)

        // Default goes back to tmux's value rather than pinning the built-in one.
        SetupLookEdits.chooseTheme(nil, writer: writer)
        SetupLookEdits.chooseDefaultFontSize(writer: writer)
        XCTAssertEqual(writer.followed, [.theme, .fontSize])
        XCTAssertEqual(writer.pinned, [.theme, .fontSize])
    }

    func testOverrideNoteShowsOnlyWhenTmuxSetsTheSetting() {
        XCTAssertNil(SetupLookRules.overrideNote(for: .theme, tmuxSets: []))
        XCTAssertNil(SetupLookRules.overrideNote(for: .theme, tmuxSets: [.fontSize]))
        XCTAssertEqual(
            SetupLookRules.overrideNote(for: .theme, tmuxSets: [.theme]),
            "Your pick overrides this server's tmux theme on this iPhone. Tap Default or use Settings to follow tmux again."
        )
        XCTAssertEqual(
            SetupLookRules.overrideNote(for: .fontSize, tmuxSets: [.fontSize]),
            "Your pick overrides this server's tmux font size on this iPhone. Tap Default or use Settings to follow tmux again."
        )
    }

    func testTheThemesDefaultChipShowsOnlyWhenTmuxSetsTheTheme() {
        let writer = FakeSetupSettingsWriter()
        XCTAssertFalse(SetupLookEdits.themeShowsDefault(writer: writer))
        writer.setupTmuxSets = [.theme]
        XCTAssertTrue(SetupLookEdits.themeShowsDefault(writer: writer))
        // Following tmux selects Default; a pick selects the theme instead.
        XCTAssertTrue(SetupLookEdits.themeFollowsTmux(writer: writer))
        SetupLookEdits.chooseTheme(.dracula, writer: writer)
        XCTAssertFalse(SetupLookEdits.themeFollowsTmux(writer: writer))
    }
}

/// Applies edits to its own settings and records which kind of write each was.
@MainActor
private final class FakeSetupSettingsWriter: ObservableObject, SetupSettingsWriting {
    @Published var setupShownSettings = TerminalSettings.default
    var setupTmuxSetsToolbar = false
    var setupTmuxSets: Set<TerminalSettingKey> = []
    var setupPinnedKeys: Set<TerminalSettingKey> = []
    var pinned: [TerminalSettingKey] = []
    var deviceOnly: [String] = []
    var followed: [TerminalSettingKey] = []

    func setupSetPinned(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        pinned.append(key)
        setupPinnedKeys.insert(key)
        mutation(&setupShownSettings)
    }

    func setupSetDeviceOnly(_ change: String, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        deviceOnly.append(change)
        mutation(&setupShownSettings)
    }

    func setupFollowTmux(_ key: TerminalSettingKey) {
        followed.append(key)
        setupPinnedKeys.remove(key)
    }
}
