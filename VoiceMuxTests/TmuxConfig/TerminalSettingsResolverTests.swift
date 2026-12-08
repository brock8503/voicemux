import XCTest
@testable import VoiceMux

final class TerminalSettingsResolverTests: XCTestCase {
    private let builtIn = TerminalSettings.builtInDefault(zoomMultipane: false)

    private func scalars(
        theme: TerminalTheme? = nil,
        font: String? = nil,
        size: TmuxFontSize? = nil,
        predicts: Bool? = nil,
        zoom: Bool? = nil,
        bells: Bool? = nil,
        keys: Bool? = nil
    ) -> TmuxConfigScalars {
        var value = TmuxConfigScalars()
        value.theme = theme
        value.fontFamily = font
        value.fontSize = size
        value.predictsTyping = predicts
        value.zoomMultipane = zoom
        value.hapticsBells = bells
        value.hapticsKeys = keys
        return value
    }

    /// A UI test's theme is the screen's theme, in the library and over a server with no theme of its own: the
    /// light screenshots were Dracula while it lost to the built-in default.
    func testAUITestsThemeWinsOverTheBuiltInDefault() {
        let settings = VoiceMuxAppDependencies.uiTestingSettings(.default, theme: "voicemuxLight")
        XCTAssertEqual(TerminalSettingsResolver.resolve(device: settings, tmux: nil, builtIn: builtIn).settings.theme, .voicemuxLight)
        XCTAssertEqual(
            TerminalSettingsResolver.resolve(device: settings, tmux: scalars(), builtIn: builtIn).settings.theme, .voicemuxLight
        )
        XCTAssertEqual(VoiceMuxAppDependencies.uiTestingSettings(.default, theme: nil), .default)
        XCTAssertEqual(VoiceMuxAppDependencies.uiTestingSettings(.default, theme: "nope"), .default)
    }

    private let mono = TerminalFontChoice(postScriptName: "Menlo-Regular", familyName: "Menlo", fileName: "m.ttf")

    private func device(overridden: Set<TerminalSettingKey>) -> TerminalSettings {
        TerminalSettings(
            fontSize: 18,
            theme: .voicemuxLight,
            zoomMultipaneWindowsByDefault: true,
            predictsTyping: false,
            vibratesForBellsAndAgents: false,
            vibratesForKeysAndButtons: false,
            font: mono,
            importedFonts: [mono],
            overriddenKeys: overridden
        )
    }

    private let tmuxAll = TmuxConfigScalars(
        theme: .dracula, fontFamily: "JetBrains Mono", fontSize: .points(12), predictsTyping: true,
        zoomMultipane: false, hapticsBells: true, hapticsKeys: true, starterShortcuts: nil
    )

    func testOverrideBeatsTmuxBeatsDefault() {
        let all = Set(TerminalSettingKey.allCases)
        let overridden = TerminalSettingsResolver.resolve(device: device(overridden: all), tmux: tmuxAll, builtIn: builtIn)
        XCTAssertEqual(overridden.settings.theme, .voicemuxLight)
        XCTAssertEqual(overridden.settings.font, mono)
        XCTAssertEqual(overridden.settings.fontSize, 18)
        XCTAssertEqual(overridden.settings.predictsTyping, false)
        XCTAssertEqual(overridden.settings.zoomMultipaneWindowsByDefault, true)
        XCTAssertEqual(overridden.settings.vibratesForBellsAndAgents, false)
        XCTAssertEqual(overridden.settings.vibratesForKeysAndButtons, false)

        let tmuxTheme = scalars(
            theme: .voicemuxDark, size: .points(14), predicts: false, zoom: true, bells: false, keys: false
        )
        let fromTmux = TerminalSettingsResolver.resolve(device: device(overridden: []), tmux: tmuxTheme, builtIn: builtIn)
        XCTAssertEqual(fromTmux.settings.theme, .voicemuxDark)
        XCTAssertEqual(fromTmux.settings.fontSize, 14)
        XCTAssertEqual(fromTmux.settings.predictsTyping, false)
        XCTAssertEqual(fromTmux.settings.zoomMultipaneWindowsByDefault, true)
        XCTAssertEqual(fromTmux.settings.vibratesForBellsAndAgents, false)
        XCTAssertEqual(fromTmux.settings.vibratesForKeysAndButtons, false)

        let fromDefault = TerminalSettingsResolver.resolve(device: device(overridden: []), tmux: nil, builtIn: builtIn)
        XCTAssertEqual(fromDefault.settings.theme, builtIn.theme)
        XCTAssertEqual(fromDefault.settings.font, builtIn.font)
        XCTAssertEqual(fromDefault.settings.fontSize, builtIn.fontSize)
        XCTAssertEqual(fromDefault.settings.predictsTyping, builtIn.predictsTyping)
        XCTAssertEqual(fromDefault.settings.zoomMultipaneWindowsByDefault, builtIn.zoomMultipaneWindowsByDefault)
        XCTAssertEqual(fromDefault.settings.vibratesForBellsAndAgents, builtIn.vibratesForBellsAndAgents)
        XCTAssertEqual(fromDefault.settings.vibratesForKeysAndButtons, builtIn.vibratesForKeysAndButtons)
    }

    func testTmuxSystemDefaultSizeMeansNil() {
        let result = TerminalSettingsResolver.resolve(
            device: device(overridden: []), tmux: scalars(size: .systemDefault), builtIn: builtIn
        )
        XCTAssertNil(result.settings.fontSize)
    }

    func testSourceReporting() {
        let tmux = scalars(theme: .dracula)
        XCTAssertEqual(
            TerminalSettingsResolver.source(of: .theme, device: device(overridden: [.theme]), tmux: tmux), .thisDevice
        )
        XCTAssertEqual(TerminalSettingsResolver.source(of: .theme, device: device(overridden: []), tmux: tmux), .tmux)
        XCTAssertEqual(TerminalSettingsResolver.source(of: .fontSize, device: device(overridden: []), tmux: tmux), .builtIn)
        XCTAssertEqual(TerminalSettingsResolver.source(of: .theme, device: device(overridden: []), tmux: nil), .builtIn)
    }

    func testTmuxValueDescription() {
        let tmux = scalars(theme: .voicemuxDark, font: "Menlo", size: .points(12), predicts: true, bells: false)
        XCTAssertEqual(TerminalSettingsResolver.tmuxValueDescription(of: .theme, tmux: tmux), "Catppuccin Mocha")
        XCTAssertEqual(TerminalSettingsResolver.tmuxValueDescription(of: .font, tmux: tmux), "Menlo")
        XCTAssertEqual(TerminalSettingsResolver.tmuxValueDescription(of: .fontSize, tmux: tmux), "12 pt")
        XCTAssertEqual(TerminalSettingsResolver.tmuxValueDescription(of: .predictsTyping, tmux: tmux), "On")
        XCTAssertEqual(TerminalSettingsResolver.tmuxValueDescription(of: .hapticsBells, tmux: tmux), "Off")
        XCTAssertNil(TerminalSettingsResolver.tmuxValueDescription(of: .zoomMultipane, tmux: tmux))
        XCTAssertNil(TerminalSettingsResolver.tmuxValueDescription(of: .theme, tmux: nil))
        XCTAssertEqual(
            TerminalSettingsResolver.tmuxValueDescription(of: .fontSize, tmux: scalars(size: .systemDefault)), "Default"
        )
    }

    func testDeviceOnlyFieldsIgnoreTmux() {
        var settings = device(overridden: [])
        settings.allowInsecureRSAHostKeys = true
        settings.toolbarKeys = TerminalToolbarKeys([.escape, .tab])
        let result = TerminalSettingsResolver.resolve(device: settings, tmux: tmuxAll, builtIn: builtIn)
        XCTAssertTrue(result.settings.allowInsecureRSAHostKeys)
        XCTAssertEqual(result.settings.toolbarKeys, settings.toolbarKeys)
        XCTAssertEqual(result.settings.importedFonts, [mono])
    }

    func testUnknownFontFallsBackWithProblem() {
        let result = TerminalSettingsResolver.resolve(
            device: device(overridden: []), tmux: scalars(font: "Fira Code"), builtIn: builtIn
        )
        XCTAssertNil(result.settings.font)
        XCTAssertEqual(
            result.problems,
            [TmuxConfigProblem(option: "@voicemux-font", code: .invalidEnum, message: "Font \"Fira Code\" is not on this iPhone.")]
        )
    }

    func testUnknownFontKeepsDeviceOverride() {
        let result = TerminalSettingsResolver.resolve(
            device: device(overridden: [.font]), tmux: scalars(font: "Fira Code"), builtIn: builtIn
        )
        XCTAssertEqual(result.settings.font, mono)
        XCTAssertTrue(result.problems.isEmpty)
    }

    func testFontMatchesImportedFamily() {
        let byFamily = TerminalSettingsResolver.resolve(
            device: device(overridden: []), tmux: scalars(font: "menlo"), builtIn: builtIn
        )
        XCTAssertEqual(byFamily.settings.font, mono)
        XCTAssertTrue(byFamily.problems.isEmpty)
        let byPostScript = TerminalSettingsResolver.resolve(
            device: device(overridden: []), tmux: scalars(font: "MENLO-regular"), builtIn: builtIn
        )
        XCTAssertEqual(byPostScript.settings.font, mono)
    }

    func testJetBrainsMonoMeansBundled() {
        let result = TerminalSettingsResolver.resolve(
            device: device(overridden: []), tmux: scalars(font: "jetbrains mono"), builtIn: builtIn
        )
        XCTAssertNil(result.settings.font)
        XCTAssertTrue(result.problems.isEmpty)
    }
}
