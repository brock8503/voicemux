import XCTest

@testable import VoiceMux

/// What each key an agent can press sends, through `VoiceMuxAppControl.input(for:)`.
@MainActor
final class AgentKeyInputTests: XCTestCase {
    private func input(
        _ base: AgentKey.Base, control: Bool = false, meta: Bool = false, shift: Bool = false
    ) throws -> VoiceMuxAppControl.KeyInput {
        try VoiceMuxAppControl.input(for: AgentKey(base: base, control: control, meta: meta, shift: shift))
    }

    private func key(
        _ code: GhosttySurfaceKeyEvent.KeyCode, _ mods: GhosttySurfaceKeyEvent.Mods = []
    ) -> VoiceMuxAppControl.KeyInput {
        .key(GhosttySurfaceKeyEvent(action: .press, keyCode: code, mods: mods))
    }

    func testEachNamedKeySendsItsKeyCode() throws {
        let expected: [(AgentKey.Base, GhosttySurfaceKeyEvent.KeyCode)] = [
            (.enter, .enter), (.escape, .escape), (.tab, .tab), (.backspace, .backspace),
            (.up, .arrowUp), (.down, .arrowDown), (.left, .arrowLeft), (.right, .arrowRight),
            (.home, .home), (.end, .end), (.pageUp, .pageUp), (.pageDown, .pageDown),
            (.delete, .delete), (.insert, .insert)
        ]
        for (base, code) in expected {
            XCTAssertEqual(try input(base), key(code), "\(base)")
        }
    }

    func testBackTabIsShiftTab() throws {
        XCTAssertEqual(try input(.backTab), key(.tab, .shift))
        XCTAssertEqual(try input(.backTab, control: true), key(.tab, [.shift, .ctrl]))
    }

    func testModifiersGoOnANamedKey() throws {
        XCTAssertEqual(try input(.left, control: true, meta: true, shift: true), key(.arrowLeft, [.ctrl, .alt, .shift]))
        XCTAssertEqual(try input(.function(12), meta: true), key(.f12, .alt))
    }

    func testFunctionKeysRunOneToTwelve() throws {
        XCTAssertEqual(try input(.function(1)), key(.f1))
        XCTAssertEqual(try input(.function(12)), key(.f12))
        XCTAssertThrowsError(try input(.function(0)))
        XCTAssertThrowsError(try input(.function(13)))
    }

    /// A character is typed: Ctrl makes it a control character, Meta puts Escape before it, Shift does nothing.
    func testACharacterIsTyped() throws {
        XCTAssertEqual(try input(.character("a")), .text("a"))
        XCTAssertEqual(try input(.character("a"), shift: true), .text("a"))
        XCTAssertEqual(try input(.character("a"), control: true, meta: true), .text("\u{1B}\u{01}"))
        XCTAssertThrowsError(try input(.character("é"), control: true))
    }
}
