import XCTest
@testable import VoiceMux

/// A pane on its alternate screen is captured as tmux captures it: the plain capture is the full-screen program's
/// screen and `-a` the shell's primary screen kept behind it. A recapture after a resize (slow on a slow link) writes
/// the plain capture to the screen the pane-state reply names, so the shell's lines there would replace the program.
final class SimulatedTmuxAlternateCaptureTests: XCTestCase {
    private func alternateServer() -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 3, name: "logs", panes: [4])
        ])
        tmux.followsClientSize = true
        tmux.scrollbackLines = 50
        tmux.hasPrinted = true
        tmux.redraw = .init(list: "alternate_after=5", reprintMilliseconds: nil)
        _ = tmux.answer("refresh-client -C 30x4")
        _ = tmux.answer("select-window -t @1")
        _ = tmux.enterAlternateScreen()
        return tmux
    }

    private func body(_ reply: String) -> String {
        let lines = reply.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.dropFirst().dropLast(2).map { $0 + "\n" }.joined()
    }

    func testThePlainCaptureOfAnAlternatePaneIsTheProgramsScreen() {
        var tmux = alternateServer()

        let screen = body(tmux.answer("capture-pane -p -e -N -q -t %4"))

        XCTAssertEqual(screen, (1...4).map { "pane 4 alternate row \($0)\n" }.joined())
    }

    func testTheSavedCaptureOfAnAlternatePaneIsTheShellsScreen() {
        var tmux = alternateServer()
        var primary = tmux
        primary.alternatePanes.remove(4)
        let shell = body(primary.answer("capture-pane -p -e -N -q -t %4"))

        let saved = body(tmux.answer("capture-pane -p -e -a -q -t %4"))

        XCTAssertFalse(shell.isEmpty)
        XCTAssertEqual(saved, shell)
    }

    func testAPaneOnItsPrimaryScreenHasNoSavedScreen() {
        var tmux = alternateServer()
        tmux.alternatePanes.remove(4)

        XCTAssertEqual(body(tmux.answer("capture-pane -p -e -a -q -t %4")), "")
    }

    /// The agent's read of a pane (`-S` with no `-E`) runs from the history into the program's screen, and the
    /// pane's history size agrees with where the screen starts in it.
    func testAReadFromTheHistoryOfAnAlternatePaneEndsWithTheProgramsScreen() {
        var tmux = alternateServer()
        let program = (1...4).map { "pane 4 alternate row \($0)\n" }.joined()

        let read = body(tmux.answer("capture-pane -p -e -N -q -S -3 -t %4"))
        let all = body(tmux.answer("capture-pane -p -e -N -q -S - -t %4"))
        let sizes = body(tmux.answer("display-message -p -t %4 '#{history_size} #{pane_height}'"))

        XCTAssertTrue(read.hasSuffix(program), read)
        XCTAssertEqual(read.split(separator: "\n", omittingEmptySubsequences: false).count - 1, 3 + 4)
        let counts = sizes.split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .newlines)) }
        XCTAssertEqual(counts.count, 2, sizes)
        XCTAssertEqual(all.split(separator: "\n", omittingEmptySubsequences: false).count - 1, counts.reduce(0, +))
        XCTAssertTrue(all.hasSuffix(program), all)
    }
}
