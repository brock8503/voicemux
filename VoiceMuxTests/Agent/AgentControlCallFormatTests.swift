import XCTest

@testable import VoiceMux

/// How the fake and recording app controls write a key down.
final class AgentControlCallFormatTests: XCTestCase {
    private func key(
        _ base: AgentKey.Base, control: Bool = false, meta: Bool = false, shift: Bool = false
    ) -> AgentKey {
        AgentKey(base: base, control: control, meta: meta, shift: shift)
    }

    func testEachKeyIsWrittenByItsName() {
        let names: [(AgentKey.Base, String)] = [
            (.character("q"), "q"), (.enter, "Enter"), (.escape, "Escape"), (.tab, "Tab"), (.backTab, "BackTab"),
            (.backspace, "Backspace"), (.up, "Up"), (.down, "Down"), (.left, "Left"), (.right, "Right"),
            (.home, "Home"), (.end, "End"), (.pageUp, "PageUp"), (.pageDown, "PageDown"), (.delete, "Delete"),
            (.insert, "Insert"), (.function(7), "F7")
        ]
        for (base, name) in names {
            XCTAssertEqual(AgentControlCallFormat.describe(key(base)), name)
        }
    }

    func testModifiersComeFirstInOneOrder() {
        XCTAssertEqual(AgentControlCallFormat.describe(key(.character("x"), control: true, meta: true, shift: true)),
                       "C-M-S-x")
        XCTAssertEqual(AgentControlCallFormat.keys([key(.up, shift: true), key(.enter)]), "S-Up Enter")
    }
}
