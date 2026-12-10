@testable import VoiceMux
import XCTest

final class ServerSetupCheckTests: XCTestCase {
    private func discovery(_ phase: SessionDiscoveryState.Phase, problem: BackendProblem? = nil) -> SessionDiscoveryState {
        SessionDiscoveryState(
            phase: phase, lastSuccessfulSessions: phase == .loaded ? [] : nil, hostKeyChallenge: nil,
            problem: problem, executablePath: phase == .loaded ? "/usr/bin/tmux" : nil
        )
    }

    func testALoadedDiscoveryWithAVersionSaysTmuxFoundAndItsVersion() {
        let check = ServerSetupCheck.from(discovery: discovery(.loaded), user: "demo", version: "3.5a")
        XCTAssertEqual(check.tmux, .found(version: "3.5a"))
        XCTAssertEqual(check.connectedLine, "Connected as demo")
        XCTAssertEqual(check.tmuxLine, "tmux 3.5a found")
    }

    func testAMissingTmuxSaysSo() {
        let check = ServerSetupCheck.from(discovery: discovery(.failed, problem: .notFound), user: "demo", version: nil)
        XCTAssertEqual(check.tmux, .missing)
        XCTAssertEqual(check.tmuxLine, "tmux not found")
        let atPath = ServerSetupCheck.from(
            discovery: discovery(.failed, problem: .notAtPath("/opt/tmux")), user: "demo", version: nil
        )
        XCTAssertEqual(atPath.tmux, .missing)
    }

    func testAVersionThatCantBeReadStillSaysFound() {
        let check = ServerSetupCheck.from(discovery: discovery(.loaded), user: "demo", version: nil)
        XCTAssertEqual(check.tmuxLine, "tmux found")
    }

    func testADiscoveryThatFailedOtherwiseCouldntCheck() {
        let check = ServerSetupCheck.from(discovery: discovery(.failed), user: "demo", version: nil)
        XCTAssertEqual(check.tmux, .unknown)
        XCTAssertEqual(check.tmuxLine, "Couldn't check for tmux")
    }

    func testParsesTmuxVersionOutput() {
        XCTAssertEqual(TmuxVersion.parse("tmux 3.5a\n"), "3.5a")
        XCTAssertEqual(TmuxVersion.parse("tmux next-3.6\n"), "next-3.6")
        XCTAssertNil(TmuxVersion.parse("bash: tmux: command not found\n"))
        XCTAssertNil(TmuxVersion.parse(""))
        XCTAssertEqual(TmuxVersion.command(executable: "/usr/bin/tmux"), "'/usr/bin/tmux' -V")
        XCTAssertEqual(TmuxVersion.command(executable: "/it's/tmux"), "'/it'\\''s/tmux' -V")
    }

    /// A path from the home folder expands there; only the leading `~/` does, and the rest stays quoted.
    func testATildePathExpandsToTheHomeFolder() {
        XCTAssertEqual(TmuxVersion.command(executable: "~/bin/tmux"), "\"$HOME\"/'bin/tmux' -V")
        XCTAssertEqual(TmuxVersion.command(executable: "~/it's/tmux"), "\"$HOME\"/'it'\\''s/tmux' -V")
        XCTAssertEqual(TmuxVersion.command(executable: "/opt/~/tmux"), "'/opt/~/tmux' -V")
        XCTAssertEqual(TmuxVersion.command(executable: "~other/tmux"), "'~other/tmux' -V")
    }
}
