import XCTest
@testable import VoiceMux

final class TmuxVoiceMuxConfigScalarTests: XCTestCase {
    private func codes(_ config: TmuxVoiceMuxConfig) -> [String] {
        config.problems.map { "\($0.option) \($0.code.rawValue)" }
    }

    func testParsesEveryScalar() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-theme": "mocha",
            "@voicemux-font": "JetBrains Mono",
            "@voicemux-font-size": "default",
            "@voicemux-predict-typing": "on",
            "@voicemux-zoom-multipane": "no",
            "@voicemux-haptics-bells": "true",
            "@voicemux-haptics-keys": "0",
            "@voicemux-starter-shortcuts": "yes",
        ])
        XCTAssertEqual(config.scalars.theme, .voicemuxDark)
        XCTAssertEqual(config.scalars.fontFamily, "JetBrains Mono")
        XCTAssertEqual(config.scalars.fontSize, .systemDefault)
        XCTAssertEqual(config.scalars.predictsTyping, true)
        XCTAssertEqual(config.scalars.zoomMultipane, false)
        XCTAssertEqual(config.scalars.hapticsBells, true)
        XCTAssertEqual(config.scalars.hapticsKeys, false)
        XCTAssertEqual(config.scalars.starterShortcuts, true)
        XCTAssertTrue(config.problems.isEmpty)
        XCTAssertEqual(TmuxVoiceMuxConfig.parse(["@voicemux-font-size": "13"]).scalars.fontSize, .points(13))
    }

    func testThemeMapping() {
        let expected: [String: TerminalTheme] = [
            "ghostty": .ghosttyDefault, "mocha": .voicemuxDark, "latte": .voicemuxLight, "dracula": .dracula,
        ]
        for (name, theme) in expected {
            XCTAssertEqual(TmuxVoiceMuxConfig.parse(["@voicemux-theme": name]).scalars.theme, theme)
        }
    }

    func testInvalidValuesAreDroppedAndReported() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-theme": "neon",
            "@voicemux-font-size": "30",
            "@voicemux-predict-typing": "maybe",
        ])
        XCTAssertEqual(
            Set(codes(config)),
            ["@voicemux-theme invalid-enum", "@voicemux-font-size out-of-range", "@voicemux-predict-typing invalid-bool"]
        )
        XCTAssertNil(config.scalars.theme)
        XCTAssertNil(config.scalars.fontSize)
        XCTAssertNil(config.scalars.predictsTyping)
    }

    func testUnknownOptionReported() {
        XCTAssertEqual(codes(.parse(["@voicemux-colour": "x"])), ["@voicemux-colour unknown-option"])
    }

    func testPatternedFamiliesAreNotUnknown() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-alias-x": "label=x send=y", "@voicemux-menu-m": "label=m items=@x"])
        XCTAssertTrue(config.problems.isEmpty)
    }

    func testOversizeValue() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-font": String(repeating: "a", count: 4097)])
        XCTAssertEqual(codes(config), ["@voicemux-font too-long"])
        XCTAssertNil(config.scalars.fontFamily)
    }

    func testNewerSchema() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-schema": "2", "@voicemux-theme": "latte"])
        XCTAssertTrue(config.isNewerSchema)
        XCTAssertEqual(codes(config), ["@voicemux-schema newer-schema"])
        XCTAssertEqual(config.scalars.theme, .voicemuxLight)
        XCTAssertFalse(TmuxVoiceMuxConfig.parse(["@voicemux-schema": "1"]).isNewerSchema)
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-schema": "99999999999999999999"]).isNewerSchema)
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-schema": "x"]).problems.isEmpty)
    }

    func testAppFormatUnsafe() {
        for unsafe in ["#(whoami)", "#{E:@x}"] {
            let config = TmuxVoiceMuxConfig.parse(["@voicemux-app-format": unsafe])
            XCTAssertEqual(codes(config), ["@voicemux-app-format unsafe-format"], unsafe)
            XCTAssertNil(config.appFormat)
        }
        XCTAssertEqual(TmuxVoiceMuxConfig.parse(["@voicemux-app-format": "#{@pane_app}"]).appFormat, "#{@pane_app}")
    }

    /// The pane query is one line per pane with tabs between fields, so a control character in the format
    /// would break pane titles and agent states: the format is refused and the default stands.
    func testAppFormatWithAControlCharacterIsUnsafe() {
        for unsafe in ["#{@pane_app}\n", "#{@pane_app}\t#{pane_id}", "a\rb", "#{@pane_app}\u{7F}", "\u{1B}[0m"] {
            let config = TmuxVoiceMuxConfig.parse(["@voicemux-app-format": unsafe])
            XCTAssertEqual(codes(config), ["@voicemux-app-format unsafe-format"], unsafe.debugDescription)
            XCTAssertNil(config.appFormat, unsafe.debugDescription)
        }
    }

    /// Settings shows where values come from only for a server that sets something for VoiceMux. The schema
    /// and revision the plugin writes on its own aren't settings.
    func testHasOptionsOnlyWhenTheServerSetsSomething() {
        XCTAssertFalse(TmuxVoiceMuxConfig.parse([:]).hasOptions)
        XCTAssertFalse(TmuxVoiceMuxConfig.parse(["@voicemux-schema": "1", "@voicemux-rev": "1700000000-1"]).hasOptions)
        XCTAssertFalse(TmuxVoiceMuxConfig.empty.hasOptions)
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-theme": "latte"]).hasOptions)
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-theme": "neon"]).hasOptions, "a refused option is a problem to show")
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-schema": "2"]).hasOptions, "a newer schema asks for an update")
        XCTAssertTrue(TmuxVoiceMuxConfig.parse(["@voicemux-alias-x": "label=x send=y"]).hasOptions)
    }
}
