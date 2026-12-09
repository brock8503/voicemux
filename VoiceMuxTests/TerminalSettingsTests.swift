import SwiftUI
import XCTest
@testable import VoiceMux

final class TerminalSettingsTests: XCTestCase {
    func testEveryThemesAccentIsItsANSIBlue() {
        XCTAssertEqual(TerminalTheme.ghosttyDefault.accentHex, 0x81A2BE)
        XCTAssertEqual(TerminalTheme.voicemuxDark.accentHex, 0x89B4FA)
        XCTAssertEqual(TerminalTheme.voicemuxLight.accentHex, 0x1E66F5)
        XCTAssertEqual(TerminalTheme.dracula.accentHex, 0xCAA9FA)
        XCTAssertEqual(Set(TerminalTheme.allCases.map(\.accentHex)).count, TerminalTheme.allCases.count)
    }

    func testDraculaPaletteGreen() {
        XCTAssertEqual(TerminalTheme.dracula.paletteHex(2), 0x50FA7B)
        XCTAssertEqual(TerminalTheme.dracula.paletteColor(2), Color(uiColor: TerminalTheme.dracula.paletteUIColor(2)))
    }

    func testGhosttyDefaultPaletteUsesBuiltInColors() {
        XCTAssertEqual(TerminalTheme.ghosttyDefault.paletteHex(1), 0xCC6666)
        XCTAssertEqual(TerminalTheme.ghosttyDefault.paletteHex(15), 0xEAEAEA)
    }

    func testPaletteOutOfRangeFallsBackToForeground() {
        XCTAssertEqual(TerminalTheme.dracula.paletteHex(16), TerminalTheme.dracula.terminalForegroundHex)
        XCTAssertEqual(TerminalTheme.dracula.paletteHex(-1), TerminalTheme.dracula.terminalForegroundHex)
    }

    func testGhosttyDefaultSettingsProduceNoGhosttyConfig() {
        XCTAssertNil(TerminalSettings(fontSize: nil, theme: .ghosttyDefault).ghosttyConfigContents)
    }

    func testTheDefaultThemeIsDracula() {
        XCTAssertEqual(TerminalSettings.default.theme, .dracula)
        let saved = try? JSONDecoder().decode(TerminalSettings.self, from: Data(#"{"fontSize":12}"#.utf8))
        XCTAssertEqual(saved?.theme, .dracula, "settings saved without a theme should get the default")
    }

    func testSettingsNormalizeExplicitFontSize() {
        XCTAssertEqual(
            TerminalSettings(fontSize: 4, theme: .ghosttyDefault).fontSize,
            TerminalSettings.minimumFontSize
        )
        XCTAssertEqual(
            TerminalSettings(fontSize: 99, theme: .ghosttyDefault).fontSize,
            TerminalSettings.maximumFontSize
        )
        XCTAssertNil(TerminalSettings(fontSize: .nan, theme: .ghosttyDefault).fontSize)
    }

    func testSettingsAcceptBoundaryFontSizesWithoutClamping() {
        XCTAssertEqual(TerminalSettings.minimumFontSize, 5)
        XCTAssertEqual(TerminalSettings(fontSize: 5, theme: .ghosttyDefault).fontSize, 5)
        XCTAssertEqual(
            TerminalSettings(fontSize: TerminalSettings.maximumFontSize, theme: .ghosttyDefault).fontSize,
            TerminalSettings.maximumFontSize
        )
    }

    func testDecodingOlderSettingsDefaultsLegacyRSAHostKeysToDisabled() throws {
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)

        let settings = try JSONDecoder().decode(TerminalSettings.self, from: data)

        XCTAssertFalse(settings.allowInsecureRSAHostKeys)
        XCTAssertFalse(settings.zoomMultipaneWindowsByDefault)
        XCTAssertEqual(settings.toolbarKeys, .default)
    }

    func testPredictTypingIsOnByDefaultAndForSettingsSavedBeforeIt() throws {
        XCTAssertTrue(TerminalSettings.default.predictsTyping)

        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        let settings = try JSONDecoder().decode(TerminalSettings.self, from: data)
        XCTAssertTrue(settings.predictsTyping)

        var off = TerminalSettings.default
        off.predictsTyping = false
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(decoded.predictsTyping)
    }

    func testHapticsAreOnByDefaultAndForSettingsSavedBeforeThem() throws {
        XCTAssertTrue(TerminalSettings.default.vibratesForBellsAndAgents)
        XCTAssertTrue(TerminalSettings.default.vibratesForKeysAndButtons)

        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        let settings = try JSONDecoder().decode(TerminalSettings.self, from: data)

        XCTAssertTrue(settings.vibratesForBellsAndAgents)
        XCTAssertTrue(settings.vibratesForKeysAndButtons)
    }

    func testTheAgentAsksBeforeTypingByDefaultAndForSettingsSavedBeforeTheSwitch() throws {
        XCTAssertFalse(TerminalSettings.default.agentTypesFreely)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(TerminalSettings.self, from: data).agentTypesFreely)

        var settings = TerminalSettings.default
        settings.agentTypesFreely = true
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.agentTypesFreely)
    }

    func testTheScreenSleepsAsUsualByDefaultAndForSettingsSavedBeforeTheSwitch() throws {
        XCTAssertFalse(TerminalSettings.default.keepsScreenOn)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(TerminalSettings.self, from: data).keepsScreenOn)

        var settings = TerminalSettings.default
        settings.keepsScreenOn = true
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.keepsScreenOn)
    }

    /// A pinch zooms panes until the user turns "Pinch to resize text" on, also for settings saved before it; the
    /// switch and a pinch's size are kept.
    func testAPinchZoomsPanesByDefaultAndForSettingsSavedBeforeTheSwitch() throws {
        XCTAssertFalse(TerminalSettings.default.pinchResizesText)
        XCTAssertNil(TerminalSettings.default.pinchedFontSize)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        let old = try JSONDecoder().decode(TerminalSettings.self, from: data)
        XCTAssertFalse(old.pinchResizesText)
        XCTAssertNil(old.pinchedFontSize)

        var settings = TerminalSettings.default
        settings.pinchResizesText = true
        settings.pinchedFontSize = 14
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.pinchResizesText)
        XCTAssertEqual(decoded.pinchedFontSize, 14)
    }

    /// The terminal draws at a pinch's size only while "Pinch to resize text" is on; Settings' Font size, which the
    /// app's text follows, stays as it is.
    func testTheTerminalDrawsAtAPinchsSizeOnlyWhileThePinchIsOn() {
        var settings = TerminalSettings(fontSize: 12, theme: .dracula)
        settings.pinchedFontSize = 18
        XCTAssertEqual(settings.terminalFontSize, 12, "off, a pinch's size is ignored")
        settings.pinchResizesText = true
        XCTAssertEqual(settings.terminalFontSize, 18)
        XCTAssertEqual(settings.fontSize, 12, "Settings' Font size stays")
        XCTAssertEqual(settings.drawnInTerminal.fontSize, 18)
        XCTAssertEqual(settings.drawnInTerminal.theme, settings.theme)

        settings.pinchedFontSize = nil
        XCTAssertEqual(settings.terminalFontSize, 12, "with no pinch yet, Font size")
        settings.fontSize = nil
        XCTAssertNil(settings.drawnInTerminal.fontSize, "and the default size with none")
    }

    /// A pinch's size is a new appearance for the terminal; Settings' Font size alone isn't while a pinch's size
    /// is drawn.
    func testAPinchsSizeIsANewTerminalAppearance() {
        var before = TerminalSettings(fontSize: 12, theme: .dracula)
        before.pinchResizesText = true
        var pinched = before
        pinched.pinchedFontSize = 16
        XCTAssertFalse(pinched.hasSameTerminalAppearance(as: before))
        var settingsOnly = pinched
        settingsOnly.fontSize = 13
        XCTAssertTrue(settingsOnly.hasSameTerminalAppearance(as: pinched))
    }

    /// A pinch steps in Font size's whole points, from the size it started at, within its limits.
    func testAPinchStepsInWholePointsAtHalfItsScaleWithinTheFontSizeLimits() {
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 1), 10)
        // A step takes twice the change in scale a whole one would: 10 at 1.1 is 10.5, not yet 11.
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 1.08), 10)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 1.12), 11)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 1.26), 11)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 1.6), 13)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 0.7), 9)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 0.5), 8)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 12, scale: 2), 18, "twice the spread is half again")
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 6), TerminalSettings.maximumFontSize)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 0.01), TerminalSettings.minimumFontSize)
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 11.6, scale: 1), 12, "the start is a whole point")
        XCTAssertEqual(TerminalSettings.pinchedFontSize(from: 10, scale: 0), 10, "no scale, no change")
        var settings = TerminalSettings.default
        settings.pinchedFontSize = 40
        XCTAssertEqual(settings.pinchedFontSize, TerminalSettings.maximumFontSize)
    }

    /// How many shell history commands the hist key and the palette list: 50 unless set, also for settings saved
    /// before the stepper, and kept within 10...200.
    func testTheShellHistoryLimitIsFiftyByDefaultAndForSettingsSavedBeforeTheStepper() throws {
        XCTAssertEqual(TerminalSettings.default.shellHistoryLimit, 50)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).shellHistoryLimit, 50)

        var settings = TerminalSettings.default
        settings.shellHistoryLimit = 30
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.shellHistoryLimit, 30)
    }

    func testAShellHistoryLimitOutsideTheRangeIsClamped() throws {
        for (stored, read) in [(5, 10), (999, 200)] {
            let data = Data(#"{"fontSize":16,"theme":"voicemuxLight","shellHistoryLimit":\#(stored)}"#.utf8)
            XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).shellHistoryLimit, read)

            var settings = TerminalSettings.default
            settings.shellHistoryLimit = stored
            XCTAssertEqual(settings.shellHistoryLimit, read)
        }
    }

    /// How much taller than the screen tmux's screen is: 2.5 unless set, also for settings saved before it, and
    /// kept within 1...4.
    func testTheTallScreenFactorIsTwoAndAHalfByDefaultAndForSettingsSavedBeforeIt() throws {
        XCTAssertEqual(TerminalSettings.default.tallScreenFactor, 2.5)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).tallScreenFactor, 2.5)

        var settings = TerminalSettings.default
        settings.tallScreenFactor = 3
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.tallScreenFactor, 3)
    }

    /// "Tall terminal" is on unless turned off, also for settings saved before it; off, the factor in use is 1
    /// (today's size) whatever the factor setting says, and the factor setting is kept for when it goes back on.
    func testTheTallTerminalIsOnByDefaultAndOffMeansAFactorOfOne() throws {
        XCTAssertTrue(TerminalSettings.default.usesTallTerminal)
        XCTAssertEqual(TerminalSettings.default.effectiveTallScreenFactor, 2.5)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(TerminalSettings.self, from: data).usesTallTerminal)

        var settings = TerminalSettings.default
        settings.tallScreenFactor = 3
        settings.usesTallTerminal = false
        XCTAssertEqual(settings.effectiveTallScreenFactor, 1)
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.usesTallTerminal)
        XCTAssertEqual(decoded.tallScreenFactor, 3)
        XCTAssertTrue(decoded.overriddenKeys.isEmpty, "the switch counted as a setting a server can set")
    }

    func testATallScreenFactorOutsideTheRangeIsClamped() throws {
        for (stored, read) in [(0.5, 1.0), (9.0, 4.0)] {
            let data = Data(#"{"fontSize":16,"theme":"voicemuxLight","tallScreenFactor":\#(stored)}"#.utf8)
            XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).tallScreenFactor, read)

            var settings = TerminalSettings.default
            settings.tallScreenFactor = stored
            XCTAssertEqual(settings.tallScreenFactor, read)
        }
    }

    /// The terminal's width is the screen's own unless set, also for settings saved before it.
    func testTerminalWidthDefaultsToTheScreensWidth() throws {
        XCTAssertEqual(TerminalSettings.default.terminalWidthPercent, 100)
        XCTAssertEqual(TerminalSettings.default.terminalWidthFactor, 1)
        let data = Data(#"{"fontSize":16,"theme":"voicemuxLight"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).terminalWidthPercent, 100)
    }

    /// The width stays within 100...200 and snaps to the nearest 10 (a half rounds up), whether set or decoded.
    func testTerminalWidthClampsAndSnapsToTenPercentSteps() throws {
        for (stored, read) in [(95, 100), (250, 200), (144, 140), (146, 150), (145, 150), (-30, 100), (200, 200)] {
            var settings = TerminalSettings.default
            settings.terminalWidthPercent = stored
            XCTAssertEqual(settings.terminalWidthPercent, read, "set \(stored)")

            let data = Data(#"{"fontSize":16,"theme":"voicemuxLight","terminalWidthPercent":\#(stored)}"#.utf8)
            XCTAssertEqual(try JSONDecoder().decode(TerminalSettings.self, from: data).terminalWidthPercent, read)
        }
    }

    /// The width is saved with the settings, and only this device has it.
    func testTerminalWidthDecodesAndDefaultsWhenMissing() throws {
        var settings = TerminalSettings.default
        settings.terminalWidthPercent = 170
        XCTAssertEqual(settings.terminalWidthFactor, 1.7, accuracy: 0.0001)
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.terminalWidthPercent, 170)
        XCTAssertTrue(decoded.overriddenKeys.isEmpty, "the width counted as a setting a server can set")
        XCTAssertTrue(decoded.hasSameTerminalAppearance(as: .default))
    }

    /// Settings' width row: the percent and the columns tmux gets at it, or the percent alone with no session.
    func testTheWidthLabel() {
        XCTAssertEqual(TerminalSettings.terminalWidthLabel(percent: 150, screenColumns: 64), "150% \u{00B7} 96 columns")
        XCTAssertEqual(TerminalSettings.terminalWidthLabel(percent: 100, screenColumns: nil), "100%")
    }

    func testEachHapticsSwitchIsSavedOnItsOwn() throws {
        for (bells, keys) in [(false, true), (true, false), (false, false)] {
            var settings = TerminalSettings.default
            settings.vibratesForBellsAndAgents = bells
            settings.vibratesForKeysAndButtons = keys

            let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))

            XCTAssertEqual(decoded, settings)
        }
    }

    func testToolbarKeysExposeCompactAndAccessibleTitles() {
        XCTAssertEqual(TerminalToolbarKey.control.toolbarTitle, "ctrl")
        XCTAssertEqual(TerminalToolbarKey.control.settingsTitle, "Control")
        XCTAssertEqual(TerminalToolbarKey.pageDown.toolbarTitle, "pgdn")
        XCTAssertEqual(TerminalToolbarKey.pageDown.settingsTitle, "Page Down")
    }

    func testToolbarKeysReuseShortcutKeyDomainForTerminalEvents() {
        let mappings: [(TerminalToolbarKey, ShortcutKey, GhosttySurfaceKeyEvent.KeyCode)] = [
            (.escape, .escape, .escape),
            (.tab, .tab, .tab),
            (.enter, .enter, .enter),
            (.backspace, .backspace, .backspace),
            (.delete, .delete, .delete),
            (.arrowUp, .arrowUp, .arrowUp),
            (.arrowDown, .arrowDown, .arrowDown),
            (.arrowLeft, .arrowLeft, .arrowLeft),
            (.arrowRight, .arrowRight, .arrowRight),
            (.home, .home, .home),
            (.end, .end, .end),
            (.pageUp, .pageUp, .pageUp),
            (.pageDown, .pageDown, .pageDown),
        ]

        for (toolbarKey, shortcutKey, keyCode) in mappings {
            XCTAssertEqual(toolbarKey.shortcutKey, shortcutKey)
            XCTAssertEqual(shortcutKey.ghosttyKeyCode, keyCode)
        }
        XCTAssertNil(TerminalToolbarKey.control.shortcutKey)
    }

    func testToolbarKeysAllowDuplicatesAndNoControl() {
        let keys = TerminalToolbarKeys(
            first: .escape,
            second: .escape,
            third: .pageDown
        )

        XCTAssertEqual(keys.values, [.escape, .escape, .pageDown])
        XCTAssertEqual(keys.modifiers, [])
        XCTAssertEqual(keys.summary, "Escape, Escape, Page Down")
        XCTAssertEqual(keys.compactSummary, "esc · esc · pgdn")
    }

    func testDefaultToolbarHasShellHistoryAfterTab() {
        XCTAssertEqual(TerminalToolbarKeys.default.values, [.control, .escape, .alt, .shift, .tab, .history])
        XCTAssertEqual(TerminalToolbarKeys.default.compactSummary, "ctrl · esc · alt +3")
        XCTAssertEqual(
            TerminalToolbarKeys.default.summary, "Control, Escape, Alt, Shift, Tab, Shell History"
        )
        XCTAssertEqual(TerminalToolbarKeys.default.modifiers, [.control, .shift, .option])
    }

    /// Shell history opens its menu: it arms nothing and sends no key of its own.
    func testShellHistoryIsAKeyThatSendsNothing() {
        XCTAssertNil(TerminalToolbarKey.history.modifier)
        XCTAssertNil(TerminalToolbarKey.history.shortcutKey)
        XCTAssertEqual(TerminalToolbarKey.history.toolbarTitle, "hist")
        XCTAssertTrue(TerminalToolbarKey.sendingKeys.contains(.history), "Settings lists it with the keys")
    }

    /// Settings saved with the toolbar as it came take the new default, with shell history and without Shift-Tab;
    /// a toolbar the user changed stays theirs.
    func testTheUnchangedOldDefaultGainsShellHistory() throws {
        let unchanged = Data(#"{"keys":["control","escape","tab","shiftTab","shift","alt"]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalToolbarKeys.self, from: unchanged), .default)

        let changed = Data(#"{"keys":["control","escape","tab","shift","alt"]}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(TerminalToolbarKeys.self, from: changed).values,
            [.control, .escape, .tab, .shift, .alt]
        )
    }

    func testToolbarKeysAddRemoveAndMoveButKeepOne() {
        var keys = TerminalToolbarKeys(first: .control, second: .escape, third: .tab)
        keys.append(.home)
        XCTAssertEqual(keys.values, [.control, .escape, .tab, .home])

        keys.move(fromOffsets: [3], toOffset: 0)
        XCTAssertEqual(keys.values, [.home, .control, .escape, .tab])
        keys.move(fromOffsets: [0], toOffset: 4)
        XCTAssertEqual(keys.values, [.control, .escape, .tab, .home])

        keys.remove(atOffsets: [1, 2])
        XCTAssertEqual(keys.values, [.control, .home])
        keys.remove(atOffsets: [0, 1])
        XCTAssertEqual(keys.values, [.control, .home], "the toolbar keeps a key")
        XCTAssertEqual(TerminalToolbarKeys([]), .default)
    }

    func testToolbarKeysSavedBeforePagesKeepTheirKeysAndGainTheSecondPage() throws {
        let data = Data(#"{"first":"escape","second":"control","third":"home"}"#.utf8)

        let keys = try JSONDecoder().decode(TerminalToolbarKeys.self, from: data)

        XCTAssertEqual(keys.values, [.escape, .control, .home, .shift, .tab, .history])
    }

    func testToolbarKeyPagesBecomeOneListAndSkipAPageWithAnUnknownKey() throws {
        let pages = Data(#"{"pages":[{"first":"control","second":"meta","third":"tab"},{"first":"alt","second":"escape","third":"tab"}]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalToolbarKeys.self, from: pages).values, [.alt, .escape, .tab])

        let unreadable = Data(#"{"pages":[{"first":"meta","second":"escape","third":"tab"}]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalToolbarKeys.self, from: unreadable), .default)
    }

    func testToolbarKeysRoundTripAndSkipAnUnknownKey() throws {
        let keys = TerminalToolbarKeys([.alt, .pageUp, .pageDown, .shift, .tab, .enter, .home])
        XCTAssertEqual(try JSONDecoder().decode(TerminalToolbarKeys.self, from: JSONEncoder().encode(keys)), keys)

        let newer = Data(#"{"keys":["control","meta","tab"]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalToolbarKeys.self, from: newer).values, [.control, .tab])
    }

    func testModifierKeysArmAndShiftTabSendsTabWithShift() {
        XCTAssertEqual(TerminalToolbarKey.modifierKeys, [.control, .shift, .alt])
        XCTAssertEqual(TerminalToolbarKey.control.modifier, .control)
        XCTAssertEqual(TerminalToolbarKey.shift.modifier, .shift)
        XCTAssertEqual(TerminalToolbarKey.alt.modifier, .option)
        XCTAssertNil(TerminalToolbarKey.shift.shortcutKey)
        XCTAssertNil(TerminalToolbarKey.alt.shortcutKey)

        XCTAssertEqual(TerminalToolbarKey.shiftTab.shortcutKey, .tab)
        XCTAssertEqual(TerminalToolbarKey.shiftTab.shortcutModifiers, .shift)
        XCTAssertEqual(TerminalToolbarKey.tab.shortcutModifiers, [])
        XCTAssertEqual(TerminalToolbarKey.shiftTab.toolbarTitle, "⇧tab")
        XCTAssertEqual(TerminalToolbarKey.shift.toolbarTitle, "shift")
        XCTAssertEqual(TerminalToolbarKey.alt.toolbarTitle, "alt")
        XCTAssertEqual(TerminalToolbarKeys(first: .shiftTab, second: .shift, third: .alt).modifiers, [.shift, .option])
    }

    func testTerminalAppearanceComparisonIgnoresNonAppearanceSettings() {
        let settings = TerminalSettings(fontSize: 13, theme: .voicemuxDark)
        let rsaOnly = TerminalSettings(
            fontSize: 13,
            theme: .voicemuxDark,
            allowInsecureRSAHostKeys: true
        )
        let fontChanged = TerminalSettings(fontSize: 14, theme: .voicemuxDark)
        let themeChanged = TerminalSettings(fontSize: 13, theme: .voicemuxLight)
        let multipaneDefaultChanged = TerminalSettings(
            fontSize: 13,
            theme: .voicemuxDark,
            zoomMultipaneWindowsByDefault: true
        )
        let toolbarKeysChanged = TerminalSettings(
            fontSize: 13,
            theme: .voicemuxDark,
            toolbarKeys: TerminalToolbarKeys(first: .escape, second: .tab, third: .enter)
        )

        XCTAssertTrue(settings.hasSameTerminalAppearance(as: rsaOnly))
        XCTAssertTrue(settings.hasSameTerminalAppearance(as: multipaneDefaultChanged))
        XCTAssertTrue(settings.hasSameTerminalAppearance(as: toolbarKeysChanged))
        XCTAssertFalse(settings.hasSameTerminalAppearance(as: fontChanged))
        XCTAssertFalse(settings.hasSameTerminalAppearance(as: themeChanged))
    }

    func testGhosttyConfigIncludesOfficialCatppuccinMochaThemeAndFont() {
        let settings = TerminalSettings(fontSize: 13, theme: .voicemuxDark)

        XCTAssertEqual(
            settings.ghosttyConfigContents,
            """
            palette = 0=#45475a
            palette = 1=#f38ba8
            palette = 2=#a6e3a1
            palette = 3=#f9e2af
            palette = 4=#89b4fa
            palette = 5=#f5c2e7
            palette = 6=#94e2d5
            palette = 7=#a6adc8
            palette = 8=#585b70
            palette = 9=#f38ba8
            palette = 10=#a6e3a1
            palette = 11=#f9e2af
            palette = 12=#89b4fa
            palette = 13=#f5c2e7
            palette = 14=#94e2d5
            palette = 15=#bac2de
            background = #1e1e2e
            foreground = #cdd6f4
            cursor-color = #f5e0dc
            cursor-text = #11111b
            selection-background = #353749
            selection-foreground = #cdd6f4
            split-divider-color = #313244
            font-size = 13
            """ + "\n"
        )
    }

    func testGhosttyConfigCanIncludeEffectiveDeviceFontSize() {
        let settings = TerminalSettings(fontSize: nil, theme: .voicemuxLight)

        XCTAssertEqual(
            settings.ghosttyConfigContents(effectiveFontSize: 11),
            """
            palette = 0=#5c5f77
            palette = 1=#d20f39
            palette = 2=#40a02b
            palette = 3=#df8e1d
            palette = 4=#1e66f5
            palette = 5=#ea76cb
            palette = 6=#179299
            palette = 7=#acb0be
            palette = 8=#6c6f85
            palette = 9=#d20f39
            palette = 10=#40a02b
            palette = 11=#df8e1d
            palette = 12=#1e66f5
            palette = 13=#ea76cb
            palette = 14=#179299
            palette = 15=#bcc0cc
            background = #eff1f5
            foreground = #4c4f69
            cursor-color = #dc8a78
            cursor-text = #eff1f5
            selection-background = #d8dae1
            selection-foreground = #4c4f69
            split-divider-color = #ccd0da
            font-size = 11
            """ + "\n"
        )
    }

    func testThemeDisplayNamesUseCatppuccinNames() {
        XCTAssertEqual(TerminalTheme.voicemuxDark.displayName, "Catppuccin Mocha")
        XCTAssertEqual(TerminalTheme.voicemuxLight.displayName, "Catppuccin Latte")
        XCTAssertEqual(TerminalTheme.voicemuxDark.pickerTitle, "Mocha")
        XCTAssertEqual(TerminalTheme.voicemuxLight.pickerTitle, "Latte")
    }

    /// A fresh install is Dracula, and the picker names Ghostty's built-in scheme for what it is.
    func testAFreshInstallIsDraculaAndThePickerNamesEachTheme() {
        XCTAssertEqual(TerminalSettings.default.theme, .dracula)
        XCTAssertEqual(TerminalTheme.allCases.map(\.pickerTitle), ["Ghostty", "Mocha", "Latte", "Dracula"])
        XCTAssertEqual(TerminalTheme.ghosttyDefault.displayName, "Ghostty Default Style Dark")
        XCTAssertEqual(TerminalTheme.ghosttyDefault.rawValue, "ghosttyDefault", "saved settings would stop decoding")
    }

    func testExplicitFontSizeOverridesDevicePolicy() {
        let settings = TerminalSettings(fontSize: 14, theme: .ghosttyDefault)

        let fontSize = GhosttyTerminalAppearancePolicy.effectiveFontSize(
            for: settings,
            deviceClass: .phone,
            contentSizeCategory: .accessibilityExtraExtraExtraLarge
        )

        XCTAssertEqual(fontSize, 14)
    }

    func testCustomFontWritesFontFamily() throws {
        let store = CustomFontStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        let fixture = try XCTUnwrap(Bundle(for: TerminalSettingsTests.self).url(forResource: "TestImport", withExtension: "ttf"))
        var settings = TerminalSettings(fontSize: 12, theme: .ghosttyDefault)
        settings.font = try store.importFont(from: fixture)
        XCTAssertTrue(settings.ghosttyConfigContents!.contains("font-family = VoiceMux Test Import\n"))
    }

    func testMissingCustomFontWritesNoFontFamily() {
        var settings = TerminalSettings(fontSize: 12, theme: .ghosttyDefault)
        settings.font = TerminalFontChoice(postScriptName: "SFMonoNF-Semibold", familyName: "SFMono Nerd Font", fileName: "x.otf")
        XCTAssertFalse(settings.ghosttyConfigContents!.contains("font-family"))
    }

    func testDefaultFontWritesNoFontFamily() {
        XCTAssertFalse((TerminalSettings(fontSize: 12, theme: .ghosttyDefault).ghosttyConfigContents ?? "").contains("font-family"))
    }

    func testSettingsWithoutFontKeysDecodeToTheDefault() throws {
        let json = Data(#"{"fontSize":12,"theme":"ghosttyDefault"}"#.utf8)
        let settings = try JSONDecoder().decode(TerminalSettings.self, from: json)
        XCTAssertNil(settings.font)
        XCTAssertEqual(settings.importedFonts, [])
    }

    func testFontChoiceRoundTrips() throws {
        let choice = TerminalFontChoice(postScriptName: "P", familyName: "F", fileName: "f.otf")
        let settings = TerminalSettings(fontSize: nil, theme: .ghosttyDefault, font: choice, importedFonts: [choice])
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    func testFontChangeIsATerminalAppearanceChange() {
        let plain = TerminalSettings(fontSize: 12, theme: .ghosttyDefault)
        var custom = plain
        custom.font = TerminalFontChoice(postScriptName: "P", familyName: "F", fileName: "f.otf")
        XCTAssertFalse(plain.hasSameTerminalAppearance(as: custom))
        XCTAssertTrue(plain.hasSameTerminalAppearance(as: plain))
    }

    // MARK: - Overridden keys

    private func decodeSettings(_ json: String, defaultZoom: Bool? = nil) throws -> TerminalSettings {
        let decoder = JSONDecoder()
        if let defaultZoom { decoder.userInfo[.terminalSettingsDefaultMultipaneZoom] = defaultZoom }
        return try decoder.decode(TerminalSettings.self, from: Data(json.utf8))
    }

    func testLegacySettingsDeriveOverriddenKeysFromDifferences() throws {
        let settings = try decodeSettings(#"{"theme":"voicemuxLight","predictsTyping":true}"#)
        XCTAssertEqual(settings.overriddenKeys, [.theme])
    }

    func testLegacyDefaultSettingsOverrideNothing() throws {
        XCTAssertEqual(try decodeSettings(#"{"theme":"dracula"}"#).overriddenKeys, [])
        XCTAssertEqual(try decodeSettings("{}").overriddenKeys, [])
    }

    func testLegacyZoomIsComparedWithTheDeviceDefault() throws {
        let sameAsDevice = try decodeSettings(
            #"{"theme":"dracula","zoomMultipaneWindowsByDefault":true}"#, defaultZoom: true
        )
        XCTAssertEqual(sameAsDevice.overriddenKeys, [])
        let differs = try decodeSettings(
            #"{"theme":"dracula","zoomMultipaneWindowsByDefault":false}"#, defaultZoom: true
        )
        XCTAssertEqual(differs.overriddenKeys, [.zoomMultipane])
    }

    func testLegacyFontSizeAndHapticsAreOverrides() throws {
        let settings = try decodeSettings(#"{"fontSize":14,"vibratesForKeysAndButtons":false}"#)
        XCTAssertEqual(settings.overriddenKeys, [.fontSize, .hapticsKeys])
    }

    func testOverriddenKeysRoundTrip() throws {
        let settings = TerminalSettings(fontSize: nil, theme: .dracula, overriddenKeys: [.theme, .hapticsBells])
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(TerminalSettings.self, from: data)
        XCTAssertEqual(decoded.overriddenKeys, [.theme, .hapticsBells])
    }

    func testStoredEmptyOverriddenKeysIsNotRederived() throws {
        let settings = try decodeSettings(#"{"theme":"voicemuxLight","overriddenKeys":[]}"#)
        XCTAssertEqual(settings.overriddenKeys, [])
    }

    func testBuiltInDefaultCarriesTheZoomChoice() {
        XCTAssertTrue(TerminalSettings.builtInDefault(zoomMultipane: true).zoomMultipaneWindowsByDefault)
        XCTAssertEqual(TerminalSettings.builtInDefault(zoomMultipane: false).theme, TerminalSettings.default.theme)
    }
}
