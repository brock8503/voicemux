@testable import VoiceMux
import XCTest

/// The setup wizard's look and key pages drive Settings' own controls; these check which writes their changes make.
@MainActor
final class SetupLookControlsTests: XCTestCase {
    func testThemeAndFontSizeArePinnedOverTheServersTmux() {
        let writer = FakeSetupSettingsWriter()
        writer.setupTmuxSets = [.theme, .fontSize]

        SetupLookEdits.setTheme(.voicemuxLight, writer: writer)
        SetupLookEdits.setFontSize(14, writer: writer)
        XCTAssertEqual(writer.pinned, [.theme, .fontSize])
        XCTAssertEqual(writer.deviceOnly, [])
        XCTAssertEqual(writer.setupShownSettings.theme, .voicemuxLight)
        XCTAssertEqual(writer.setupShownSettings.fontSize, 14)
    }

    func testThisIPhonesSettingsAreNotPinned() {
        let writer = FakeSetupSettingsWriter()
        SetupLookEdits.setPinchResizesText(true, writer: writer)
        SetupLookEdits.setKeepsScreenOn(true, writer: writer)
        SetupLookEdits.setUsesTallTerminal(false, writer: writer)
        SetupLookEdits.setTerminalWidthPercent(150, writer: writer)
        SetupLookEdits.setHistoryLimit(80, writer: writer)
        XCTAssertEqual(writer.pinned, [])
        XCTAssertEqual(writer.deviceOnly, ["pinch", "screen", "screen", "screen", "historyLimit"])
        let shown = writer.setupShownSettings
        XCTAssertTrue(shown.pinchResizesText)
        XCTAssertTrue(shown.keepsScreenOn)
        XCTAssertFalse(shown.usesTallTerminal)
        XCTAssertEqual(shown.terminalWidthPercent, 150)
        XCTAssertEqual(shown.shellHistoryLimit, 80)
    }

    func testTurningPinchOffDropsThePinchedSize() {
        let writer = FakeSetupSettingsWriter()
        writer.setupShownSettings.pinchResizesText = true
        writer.setupShownSettings.pinchedFontSize = 14
        SetupLookEdits.setPinchResizesText(false, writer: writer)
        XCTAssertNil(writer.setupShownSettings.pinchedFontSize)
    }

    func testTheKeyListsSaveOnlyTheListThatChanged() {
        let writer = FakeSetupSettingsWriter()
        let bindings = SetupLookBindings(writer: writer)

        var edited = writer.setupShownSettings
        edited.toolbarKeys = TerminalToolbarKeys([.escape])
        bindings.inputLists.wrappedValue = edited
        XCTAssertEqual(writer.deviceOnly, ["toolbarKeys"])
        XCTAssertEqual(writer.setupShownSettings.toolbarKeys.values, [.escape])

        edited = writer.setupShownSettings
        edited.composerBase = [.key(.tab)]
        edited.theme = .voicemuxLight
        bindings.inputLists.wrappedValue = edited
        XCTAssertEqual(writer.deviceOnly, ["toolbarKeys", "composerRow"])
        XCTAssertEqual(writer.setupShownSettings.composerBase, [.key(.tab)])
        XCTAssertNotEqual(writer.setupShownSettings.theme, .voicemuxLight, "the key lists saved the theme")

        bindings.inputLists.wrappedValue = writer.setupShownSettings
        XCTAssertEqual(writer.deviceOnly.count, 2)
    }

    func testUseDefaultSizeAndTheStepperRoundTrip() {
        let writer = FakeSetupSettingsWriter()
        let bindings = SetupLookBindings(writer: writer)
        XCTAssertTrue(bindings.useDefaultFontSize.wrappedValue)

        bindings.useDefaultFontSize.wrappedValue = false
        XCTAssertEqual(writer.setupShownSettings.fontSize, TerminalSettings.defaultExplicitFontSize)
        bindings.explicitFontSize.wrappedValue = 13
        XCTAssertEqual(writer.setupShownSettings.fontSize, 13)
        bindings.explicitFontSize.wrappedValue = 99
        XCTAssertEqual(writer.setupShownSettings.fontSize, TerminalSettings.maximumFontSize)
        bindings.useDefaultFontSize.wrappedValue = true
        XCTAssertNil(writer.setupShownSettings.fontSize)
        XCTAssertEqual(Set(writer.pinned), [.fontSize])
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

    func testToolbarNoteOnlyWhenTmuxSetsTheToolbar() {
        XCTAssertNil(SetupLookRules.toolbarNote(tmuxSetsToolbar: false))
        XCTAssertEqual(
            SetupLookRules.toolbarNote(tmuxSetsToolbar: true),
            "This server's tmux config sets its own toolbar; these keys are for other servers."
        )
    }
}

/// Applies edits to its own settings and records which kind of write each was.
@MainActor
final class FakeSetupSettingsWriter: SetupSettingsWriting {
    var setupShownSettings = TerminalSettings.default
    var setupTmuxSetsToolbar = false
    var setupTmuxSets: Set<TerminalSettingKey> = []
    var pinned: [TerminalSettingKey] = []
    var deviceOnly: [String] = []
    var followed: [TerminalSettingKey] = []

    func setupSetPinned(_ key: TerminalSettingKey, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        pinned.append(key)
        mutation(&setupShownSettings)
    }

    func setupSetDeviceOnly(_ change: String, _ mutation: @escaping (inout TerminalSettings) -> Void) {
        deviceOnly.append(change)
        mutation(&setupShownSettings)
    }

    func setupFollowTmux(_ key: TerminalSettingKey) {
        followed.append(key)
    }
}
