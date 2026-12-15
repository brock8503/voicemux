import XCTest

@testable import VoiceMux

/// tmux's keypad keys (KP0 to KP9, KP/ KP* KP- KP+ KP. KPEnter) parse, press the Mac keypad key, and reach a tmux
/// pane by name, so tmux encodes them for the pane's keypad mode.
@MainActor
final class AgentKeypadKeyTests: XCTestCase {
    /// Each name with its key code: the mac column of Ghostty's own table (ghostty-src src/input/keycodes.zig, the
    /// Numpad rows), which the kit reads on iOS. Written out, not computed: KP8 skips 0x5A, which is F20.
    private static let keypad: [(name: String, code: UInt32)] = [
        ("KP0", 0x52), ("KP1", 0x53), ("KP2", 0x54), ("KP3", 0x55), ("KP4", 0x56),
        ("KP5", 0x57), ("KP6", 0x58), ("KP7", 0x59), ("KP8", 0x5B), ("KP9", 0x5C),
        ("KP.", 0x41), ("KP*", 0x43), ("KP+", 0x45), ("KP/", 0x4B), ("KP-", 0x4E), ("KPEnter", 0x4C)
    ]

    private func press(_ code: UInt32, _ mods: GhosttySurfaceKeyEvent.Mods = []) -> GhosttySurfaceKeyEvent {
        GhosttySurfaceKeyEvent(keyCode: .init(rawValue: code), mods: mods)
    }

    func testEachKeypadNameParsesInAnyCaseAndWithModifiers() throws {
        for (name, _) in Self.keypad {
            let plain = try AgentKeyParser.parse(name)
            XCTAssertEqual(try AgentKeyParser.parse(name.lowercased()), plain, name)
            let modified = try AgentKeyParser.parse("C-M-S-" + name)
            XCTAssertEqual(modified, AgentKey(base: plain.base, control: true, meta: true, shift: true), name)
            XCTAssertFalse(plain.control || plain.meta || plain.shift, name)
        }
    }

    func testEachKeypadKeyPressesItsMacKeypadKeyAndKeepsItsModifiers() throws {
        for (name, code) in Self.keypad {
            XCTAssertEqual(try VoiceMuxAppControl.input(for: AgentKeyParser.parse(name)), .key(press(code)), name)
        }
        XCTAssertEqual(try VoiceMuxAppControl.input(for: AgentKeyParser.parse("C-KP+")), .key(press(0x45, .ctrl)))
    }

    func testATmuxPaneGetsEachKeypadKeyByItsTmuxName() {
        for (name, code) in Self.keypad {
            XCTAssertEqual(TerminalNamedKey(press(code))?.tmuxName, name)
        }
        XCTAssertEqual(TerminalNamedKey(press(0x57, [.ctrl, .shift]))?.tmuxName, "C-S-KP5")
        XCTAssertNil(TerminalNamedKey(GhosttySurfaceKeyEvent(action: .release, keyCode: .init(rawValue: 0x4C))))
        // F20 sits between KP7 and KP8; tmux has no name for it.
        XCTAssertNil(TerminalNamedKey(press(0x5A)))
    }

    /// A pane with no named-key input path (not a tmux pane) gets the kit's own encoding of the keypad press.
    func testAPaneWithoutNamedKeysGetsTheKitsKeypadPress() {
        var encoded: [GhosttySurfaceKeyEvent] = []
        XCTAssertTrue(TerminalNamedKey.route(press(0x57), nil) { encoded.append($0); return true })
        XCTAssertEqual(encoded, [press(0x57)])
    }

    func testKeypadNamesTmuxDoesNotHaveAreRefusedNamingTheKeyAndSayingNothingWasSent() {
        for name in ["KP", "KP=", "KP10", "KPx", "KPEnterx", "C-KP"] {
            XCTAssertThrowsError(try AgentKeyParser.parse(name), name) { error in
                let message = error.localizedDescription
                XCTAssertTrue(message.hasPrefix("Unknown key \(name) in keys; nothing was sent."), message)
            }
        }
    }
}
