@testable import VoiceMux
import XCTest

/// The simulated server shows a key sent by name as the bytes tmux writes a tmux-256color pane for it.
final class SimulatedTmuxNamedKeyInputTests: XCTestCase {
    func testHomeAndEndAreTheirTmux256ColorBytes() {
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -t %0 Home"), Data("\u{1B}[1~".utf8))
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -t %2 End"), Data("\u{1B}[4~".utf8))
    }

    func testModifiedHomeAndEndAreXtermsModifiedForms() {
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -t %0 S-Home"), Data("\u{1B}[1;2H".utf8))
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -t %0 C-M-S-End"), Data("\u{1B}[1;8F".utf8))
    }

    func testOtherNamedKeysCarryNoInput() {
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "send-keys -t %0 Enter"))
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "send-keys -t %0 X-Home"))
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "send-keys -t %0"))
    }
}
