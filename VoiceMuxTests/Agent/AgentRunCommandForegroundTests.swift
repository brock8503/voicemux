import XCTest
@testable import VoiceMux

/// run_command types a line and waits for the pane to be back at a shell. Into a pane running less, the exploratory
/// pass on tmux 3.8 (2026-12-15) saw the line go to less and no answer for the whole wait (up to 110 s). It now
/// refuses at once when tmux names a full-screen program that takes keys, such as less or vim; send_keys and
/// type_text still drive it. Other programs, such as ssh or a REPL, still get the line (review, 2026-12-15).
extension AgentDeadPaneInputTests {
    static func keyProgramMessage(_ program: String) -> String {
        "Pane %0 is running \(program), which takes keys rather than command lines, so run_command would type into "
            + "\(program) and wait for a prompt that doesn't come. Quit \(program) first with send_keys, or drive it "
            + "with send_keys or type_text."
    }

    /// A live pane, not in a mode, whose foreground program tmux names `program` (nil: tmux answers only the
    /// dead and mode fields, as before). The paste is refused, so run_command stops after typing rather than
    /// waiting on the fake's output.
    private static func foregroundTransport(_ program: String?) -> ScriptedTmuxServerTransport {
        ScriptedTmuxServerTransport { line in
            if line.hasPrefix("if-shell") { return .error("no input to this pane") }
            if line.contains("#{pane_dead}") { return .body(program.map { "0 0 \($0)" } ?? "0 0") }
            if line.hasPrefix("list-windows -F '#{window_id} #{window_index}'") { return .body("@0 1") }
            if line.contains("#{pane_current_command}") { return .body(program ?? "zsh") }
            return .body("")
        }
    }

    /// The lines sent from `start` on that give the pane input or leave a mode.
    private func typedLines(_ transport: ScriptedTmuxServerTransport, from start: Int) async -> [String] {
        await transport.lines.dropFirst(start).filter {
            $0.hasPrefix("copy-mode") || $0.hasPrefix("send-keys") || $0.hasPrefix("if-shell")
                || $0.hasPrefix("set-buffer") || $0.hasPrefix("paste-buffer")
        }
    }

    func testRunningACommandInAPaneRunningLessRefusesAtOnceAndTypesNothing() async throws {
        let transport = Self.foregroundTransport("less")
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        let began = ContinuousClock.now
        let error = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        XCTAssertEqual(error, .failed(Self.keyProgramMessage("less")))
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(5), "waited rather than refusing")
        let sent = await typedLines(transport, from: start)
        XCTAssertEqual(sent, [], "typed into less: \(sent)")
    }

    func testRunningACommandInAPaneAtALoginShellTypesIt() async throws {
        let transport = Self.foregroundTransport("-zsh")
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        let error = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        XCTAssertNotEqual(error, .failed(Self.keyProgramMessage("-zsh")))
        let sent = await typedLines(transport, from: start)
        XCTAssertFalse(sent.isEmpty, "nothing was typed at the shell")
    }

    /// Over ssh (or in a REPL) the line runs at the far end: it is typed as before.
    func testRunningACommandInAPaneRunningSshOrPythonTypesItAsBefore() async throws {
        for program in ["ssh", "python3"] {
            let transport = Self.foregroundTransport(program)
            let (control, window) = try await makeControl(transport: transport)
            defer { window.isHidden = true }
            let start = await transport.lines.count
            let error = await failure {
                _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115))
            }
            XCTAssertNotEqual(error, .failed(Self.keyProgramMessage(program)))
            let sent = await typedLines(transport, from: start)
            XCTAssertFalse(sent.isEmpty, "nothing was typed into \(program)")
        }
    }

    func testRunningACommandWhenTmuxDoesntNameTheProgramTypesItAsBefore() async throws {
        let transport = Self.foregroundTransport(nil)
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        _ = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        let sent = await typedLines(transport, from: start)
        XCTAssertFalse(sent.isEmpty, "nothing was typed when tmux didn't name the program")
    }

    func testKeysAndTextStillGoToAPaneRunningVim() async throws {
        let transport = Self.foregroundTransport("vim")
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        let keys = await failure {
            try await control.sendKeys([AgentKey(base: .enter, control: false, meta: false, shift: false)], pane: "%0")
        }
        XCTAssertNil(keys)
        _ = await failure { try await control.typeText("ihello", submit: false, pane: "%0") }
        let sent = await typedLines(transport, from: start)
        XCTAssertGreaterThanOrEqual(sent.count, 2, "keys or text didn't reach vim: \(sent)")
    }
}
