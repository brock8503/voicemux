import XCTest
@testable import VoiceMux

/// A picture whose last chunk a slow link holds (`VOICEMUX_UI_TEST_TMUX_PICTURE_HELD`): when the client's
/// `pause-after` age is shorter than the hold, tmux pauses the pane and drops the rest of the upload, and the
/// placeholders it prints after; otherwise the rest comes as `%extended-output` with its age.
final class SimulatedTmuxHeldPictureTests: XCTestCase {
    private static let oneWindow = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
    /// The last capture of the pane's hydration, after which its program uploads the picture.
    private static let hydrated = "capture-pane -p -P -C -t %0"

    private func server(held: String? = "12", lines: String? = nil) throws -> SimulatedTmuxServer {
        var environment = [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.oneWindow,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "client_pause",
            "VOICEMUX_UI_TEST_TMUX_PICTURE": "23"
        ]
        environment["VOICEMUX_UI_TEST_TMUX_PICTURE_HELD"] = held
        environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = lines
        return try XCTUnwrap(SimulatedTmuxServer(environment: environment))
    }

    func testTheHoldIsReadInSeconds() throws {
        XCTAssertEqual(try server().pictureHeld, .seconds(12))
        XCTAssertNil(try server(held: nil).pictureHeld)
    }

    func testTheServerKeepsTheClientsLastPauseAfterAge() throws {
        var tmux = try server()
        XCTAssertNil(tmux.pauseAfter)
        XCTAssertEqual(tmux.answer("refresh-client -f pause-after=10"), "%begin 1 2 1\n%end 1 2 1\n")
        XCTAssertEqual(tmux.pauseAfter, .seconds(10))
        _ = tmux.answer("refresh-client -f pause-after=300")
        XCTAssertEqual(tmux.pauseAfter, .seconds(300))
    }

    func testThePictureIsNeitherPrintedNorCapturedBeforeItsUpload() throws {
        var tmux = try server()
        XCTAssertFalse(tmux.scrollbackOutput.contains("kitty-img"))
        XCTAssertFalse(tmux.printedRows(of: 0).contains("$ kitty-img photo.png"))
        tmux.picturePrinted = true
        XCTAssertTrue(tmux.printedRows(of: 0).contains("$ kitty-img photo.png"), "tmux keeps what it printed")
        XCTAssertTrue(try server(held: nil).scrollbackOutput.contains("kitty-img"), "a picture not held prints at once")
    }

    func testAnAgeShorterThanTheHoldPausesThePaneAndDropsTheRest() async throws {
        var tmux = try server()
        _ = tmux.answer("refresh-client -f pause-after=10")
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await SimulatedTmuxTransportStartTests.output(of: transport, sending: Self.hydrated) {
            $0.contains("%pause %0\n")
        }
        let text = pieces.map(\.text).joined()
        let (first, last) = SimulatedTmuxServer.pictureUploadInTwo(id: 23, placed: true)
        XCTAssertTrue(text.contains("%output %0 $ kitty-img photo.png\\015\\012" + first + "\n"), text)
        XCTAssertFalse(text.contains(last), "tmux dropped the rest")
        XCTAssertFalse(text.contains("%extended-output"))
    }

    /// The pane's program runs kitty-img after the pane has printed its lines, so the command comes below them.
    func testThePictureComesAfterThePanesLines() async throws {
        var tmux = try server(lines: "3")
        _ = tmux.answer("refresh-client -f pause-after=300")
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await SimulatedTmuxTransportStartTests.output(of: transport, sending: Self.hydrated) {
            $0.contains("kitty-img")
        }
        let text = pieces.map(\.text).joined()
        let lines = try XCTUnwrap(text.range(of: "pane 0 line 3"), text)
        let command = try XCTUnwrap(text.range(of: "kitty-img"), text)
        XCTAssertLessThan(lines.lowerBound, command.lowerBound, "the command came before the pane's lines")
    }

    /// A capture after the upload holds what the pane printed and nothing else: the lines, the command, the
    /// picture's rows and the prompt, as the live output left them.
    func testACaptureHoldsWhatThePanePrinted() throws {
        var tmux = try server(lines: "2")
        tmux.picturePrinted = true
        let picture = "\u{1b}[38;5;23m" + String(repeating: "\u{10EEEE}", count: 12) + "\u{1b}[39m"
        XCTAssertEqual(
            tmux.printedRows(of: 0),
            ["pane 0 line 1", "pane 0 line 2", "$ kitty-img photo.png", picture, picture, picture, "$"]
        )
    }

    func testNothingIsUploadedBeforeThePaneHydrates() async throws {
        let transport = SimulatedTmuxControlTransport(server: try server())
        let pieces = try await SimulatedTmuxTransportStartTests.output(of: transport, limit: .seconds(3)) { _ in false }
        XCTAssertFalse(pieces.map(\.text).joined().contains("kitty-img"))
    }

    func testALongerAgeLetsTheRestComeWithItsAge() async throws {
        var tmux = try server()
        _ = tmux.answer("refresh-client -f pause-after=300")
        let transport = SimulatedTmuxControlTransport(server: tmux)
        let pieces = try await SimulatedTmuxTransportStartTests.output(of: transport, sending: Self.hydrated) {
            $0.hasSuffix("$ \n")
        }
        let text = pieces.map(\.text).joined()
        let (first, last) = SimulatedTmuxServer.pictureUploadInTwo(id: 23, placed: true)
        let row = "\\033[38;5;23m" + String(repeating: "\u{10EEEE}", count: 12) + "\\033[39m\\015\\012"
        let rows = String(repeating: row, count: 3)
        XCTAssertTrue(text.contains(first), text)
        XCTAssertTrue(text.contains("%extended-output %0 12000 : " + last + rows + "$ \n"), text)
        XCTAssertFalse(text.contains("%pause"))
    }
}
