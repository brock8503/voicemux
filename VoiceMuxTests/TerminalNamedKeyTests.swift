@testable import VoiceMux
import XCTest

/// Home and End go to a tmux pane by name, so tmux encodes them for tmux-256color; every other key keeps the kit's
/// bytes.
final class TerminalNamedKeyTests: XCTestCase {
    private func name(_ event: GhosttySurfaceKeyEvent) -> String? {
        TerminalNamedKey(event)?.tmuxName
    }

    func testHomeAndEndHaveTheirNames() {
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .home)), "Home")
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .end)), "End")
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(action: .repeat, keyCode: .end)), "End")
    }

    func testModifiersComeFirstInTmuxOrder() {
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .home, mods: .shift)), "S-Home")
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .end, mods: [.ctrl, .alt, .shift])), "C-M-S-End")
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .end, mods: .altRight)), "M-End")
        XCTAssertEqual(name(GhosttySurfaceKeyEvent(keyCode: .home, mods: .caps)), "Home")
    }

    func testOtherKeysReleasesComposingAndCommandKeepTheKitsBytes() {
        XCTAssertNil(name(GhosttySurfaceKeyEvent(keyCode: .arrowUp)))
        XCTAssertNil(name(GhosttySurfaceKeyEvent(keyCode: .delete)))
        XCTAssertNil(name(GhosttySurfaceKeyEvent(action: .release, keyCode: .end)))
        XCTAssertNil(name(GhosttySurfaceKeyEvent(keyCode: .end, composing: true)))
        XCTAssertNil(name(GhosttySurfaceKeyEvent(keyCode: .home, mods: .super)))
    }
}
