import XCTest
@testable import VoiceMux

/// The UI tests' tmux server says the version `VOICEMUX_UI_TEST_TMUX_VERSION` names, so a test can run libghostty's
/// control client against the 3.2 to 3.8 servers users run; without it the server keeps its old answer.
final class SimulatedTmuxVersionTests: XCTestCase {
    private static let windows = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#

    private func version(_ environment: [String: String]) throws -> [String] {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: environment))
        return tmux.answer("display-message -p '#{version}'").components(separatedBy: "\n")
            .filter { !$0.isEmpty && !$0.hasPrefix("%") }
    }

    func testTheKnobNamesTheVersion() throws {
        let environment = ["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows, "VOICEMUX_UI_TEST_TMUX_VERSION": "3.8"]
        XCTAssertEqual(try version(environment), ["3.8"])
    }

    func testWithoutTheKnobTheServerSaysWhatItDidBefore() throws {
        XCTAssertEqual(try version(["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows]), ["3.1"])
    }
}
