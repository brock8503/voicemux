import XCTest

@testable import VoiceMux

final class TmuxVoiceMuxConfigListTests: XCTestCase {
    private func codes(_ config: TmuxVoiceMuxConfig) -> Set<String> {
        Set(config.problems.map { "\($0.option) \($0.code.rawValue)" })
    }

    func testAliasSendAndInsert() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": #"label=/compact send="/compact{Enter}""#,
            "@voicemux-alias-ultra": #"label=🧠 symbol=brain hint="Think hard" insert="ultrathink {Enter}""#,
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(
            config.aliases["compact"],
            TmuxAlias(
                name: "compact", label: "/compact", symbol: nil, hint: nil,
                action: .send([.text("/compact"), .key(.enter, [])]), sourceText: "/compact{Enter}"
            )
        )
        XCTAssertEqual(
            config.aliases["ultra"],
            TmuxAlias(
                name: "ultra", label: "🧠", symbol: "brain", hint: "Think hard",
                action: .insert("ultrathink \n"), sourceText: "ultrathink {Enter}"
            )
        )
    }

    func testAliasNeedsLabelAndOneAction() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-nolabel": "send=x",
            "@voicemux-alias-noaction": "label=x",
            "@voicemux-alias-both": "label=x send=a insert=b",
        ])
        XCTAssertEqual(codes(config), [
            "@voicemux-alias-nolabel missing-field",
            "@voicemux-alias-noaction missing-field",
            "@voicemux-alias-both missing-field",
        ])
        XCTAssertEqual(config.aliases, [:])
    }

    func testLabelTooLong() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-alias-x": "label=12345678901234567 send=x"])
        XCTAssertEqual(codes(config), ["@voicemux-alias-x too-long"])
        XCTAssertNil(config.aliases["x"])
    }

    func testLabelsAndHintsRejectControlCharacters() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-label": "label=\"a\u{1B}[31mb\" send=x",
            "@voicemux-alias-hint": "label=x hint=\"a\u{7F}\" send=x",
            "@voicemux-toolbar-default": "esc=\"x\u{07}\" tab",
        ])
        XCTAssertEqual(codes(config), [
            "@voicemux-alias-label bad-grammar",
            "@voicemux-alias-hint bad-grammar",
            "@voicemux-toolbar-default bad-grammar",
        ])
        XCTAssertEqual(config.aliases, [:])
        XCTAssertEqual(config.toolbars["default"], [.key(.tab, label: nil)])
    }

    func testListParsesKeysReferencesAndLabels() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-compact": #"label=/compact send="/compact{Enter}""#,
            "@voicemux-alias-int": #"label=^C send="{C-c}""#,
            "@voicemux-toolbar-claude": #"esc=⎋ shift-tab @compact "@int=^C""#,
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.toolbars["claude"], [
            .key(.escape, label: "⎋"),
            .key(.shiftTab, label: nil),
            .reference("compact", label: nil),
            .reference("int", label: "^C"),
        ])
        XCTAssertTrue(config.definesAny(.toolbar))
        XCTAssertFalse(config.definesAny(.composer))
    }

    func testShellHistoryIsTheHistKey() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-default": "esc hist"])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.toolbars["default"], [.key(.escape, label: nil), .key(.history, label: nil)])
    }

    func testUnknownReferenceDropped() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-composer-claude": "@ultra esc"])
        XCTAssertEqual(codes(config), ["@voicemux-composer-claude unknown-reference"])
        XCTAssertEqual(config.composers["claude"], [.key(.escape, label: nil)])
    }

    func testReferenceToARefusedAliasIsDroppedQuietly() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-alias-long": "label=12345678901234567 send=x",
            "@voicemux-alias-huge": "label=x send=" + String(repeating: "a", count: 4100),
            "@voicemux-menu-git": "label=git items=@long",
            "@voicemux-toolbar-default": "@long @huge @git esc",
        ])
        XCTAssertEqual(codes(config), ["@voicemux-alias-long too-long", "@voicemux-alias-huge too-long"])
        XCTAssertEqual(config.toolbars["default"], [.key(.escape, label: nil)])
    }

    func testListLimit41Items() {
        let value = Array(repeating: "esc", count: 40).joined(separator: " ") + " tab"
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-default": value])
        XCTAssertEqual(codes(config), ["@voicemux-toolbar-default too-many"])
        XCTAssertEqual(config.toolbars["default"], Array(repeating: .key(.escape, label: nil), count: 40))
    }

    func testBadProfileName() {
        let config = TmuxVoiceMuxConfig.parse([
            "@voicemux-toolbar-Claude": "esc",
            "@voicemux-composer-": "esc",
        ])
        XCTAssertEqual(codes(config), ["@voicemux-toolbar-Claude bad-grammar", "@voicemux-composer- bad-grammar"])
        XCTAssertFalse(config.definesAny(.toolbar))
    }

    func testFamiliesPastTheirLimitAreTheLastByName() {
        var options: [String: String] = [:]
        for i in 1...33 { options[String(format: "@voicemux-toolbar-p%02d", i)] = "esc" }
        let config = TmuxVoiceMuxConfig.parse(options)
        XCTAssertEqual(codes(config), ["@voicemux-toolbar-p33 too-many"])
        XCTAssertEqual(config.toolbars.count, 32)
    }

    func testARefusedListIsDroppedNotKeptEmpty() {
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-vim": "esc=\"x tab"])
        XCTAssertEqual(codes(config), ["@voicemux-toolbar-vim bad-grammar"])
        XCTAssertNil(config.toolbars["vim"])
        XCTAssertFalse(config.definesAny(.toolbar))
    }

    func testATooLongListIsDroppedNotKeptEmpty() {
        let value = String(repeating: "tab ", count: 1100)
        XCTAssertGreaterThan(value.utf8.count, TmuxVoiceMuxConfig.maxValueBytes)
        let config = TmuxVoiceMuxConfig.parse(["@voicemux-toolbar-vim": value, "@voicemux-composer-vim": value])
        XCTAssertEqual(codes(config), ["@voicemux-toolbar-vim too-long", "@voicemux-composer-vim too-long"])
        XCTAssertNil(config.toolbars["vim"])
        XCTAssertNil(config.composers["vim"])
        XCTAssertFalse(config.definesAny(.toolbar))
        XCTAssertFalse(config.definesAny(.composer))
    }

    func testUnknownAliasFieldDependsOnTheSchema() {
        let current = TmuxVoiceMuxConfig.parse(["@voicemux-alias-x": "label=x send=y color=red"])
        XCTAssertEqual(codes(current), ["@voicemux-alias-x bad-grammar"])
        XCTAssertNil(current.aliases["x"])

        let newer = TmuxVoiceMuxConfig.parse([
            "@voicemux-schema": "2",
            "@voicemux-alias-x": "label=x send=y color=red",
        ])
        XCTAssertEqual(codes(newer), ["@voicemux-schema newer-schema"])
        XCTAssertEqual(newer.aliases["x"]?.action, .send([.text("y")]))
    }
}
