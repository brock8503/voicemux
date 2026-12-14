import XCTest
@testable import VoiceMux

/// A paste reaches the simulated server as `set-buffer` with the text, then `paste-buffer`: the text is its input.
final class SimulatedTmuxPasteInputTests: XCTestCase {
    func testASetBufferIsReadAsItsTextWithTheOctalEscapesUndone() {
        XCTAssertEqual(
            SimulatedTmuxServer.sentInput(in: #"set-buffer -b vm -- "say \042hi\042\012""#), Data("say \"hi\"\n".utf8)
        )
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: #"set-buffer -b vm -- "a\134b""#), Data(#"a\b"#.utf8))
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "set-buffer -b vm"))
    }
}
