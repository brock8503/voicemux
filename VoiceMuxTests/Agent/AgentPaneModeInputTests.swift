import XCTest
@testable import VoiceMux

/// A pane showing tmux's copy mode (or another mode) gives its keys to the mode. On tmux 3.8 run_command's C-e C-u
/// went to the mode, its paste left the mode (GhosttyKit sends `copy-mode -q` first), and Enter ran the prompt's old
/// text joined to the command; send_keys drove the mode. Keys now leave the mode first, with `copy-mode -q` (user OK
/// 2026-12-14, exit copy mode then type).
extension AgentDeadPaneInputTests {
    private static var enter: AgentKey { AgentKey(base: .enter, control: false, meta: false, shift: false) }
    private static let leaveMode = "copy-mode -q -t %0"
    static let stuckMessage = "Pane %0 is showing a tmux mode such as copy mode and didn't leave it, so input would go "
        + "to the mode rather than its program. Ask the user to leave the mode."

    /// A live pane in a mode until `copy-mode -q` leaves it (or refuses, when `leaves` is false). The paste is
    /// refused, so run_command stops after typing rather than waiting on the fake's output.
    private static func modeTransport(leaves: Bool = true, inMode: Bool = true) -> ScriptedTmuxServerTransport {
        let state = ModeState(inMode: inMode)
        return ScriptedTmuxServerTransport { line in
            if line.hasPrefix("copy-mode -q") {
                guard leaves else { return .error("not in a mode") }
                state.inMode = false
                return .body("")
            }
            if line.hasPrefix("if-shell") { return .error("no input to this pane") }
            if line.contains("#{pane_dead}") { return .body(state.inMode ? "0 1" : "0 0") }
            if line.hasPrefix("list-windows -F '#{window_id} #{window_index}'") { return .body("@0 1") }
            if line.contains("#{pane_current_command}") { return .body("zsh") }
            return .body("")
        }
    }

    /// The lines sent from `start` on that leave the mode or give the pane input, in order.
    private func inputLines(_ transport: ScriptedTmuxServerTransport, from start: Int) async -> [String] {
        await transport.lines.dropFirst(start).filter {
            $0.hasPrefix("copy-mode") || $0.hasPrefix("send-keys") || $0.hasPrefix("if-shell")
        }
    }

    /// GhosttyKit's paste leaves the mode itself; this pins that type_text relies on it.
    func testTypingIntoAPaneInCopyModeLeavesTheModeFirst() async throws {
        let transport = Self.modeTransport()
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        _ = await failure { try await control.typeText("hello", submit: false, pane: "%0") }
        let sent = await inputLines(transport, from: start)
        XCTAssertEqual(sent.first, Self.leaveMode, "typed into the mode: \(sent)")
        XCTAssertGreaterThan(sent.count, 1, "nothing was typed after leaving the mode")
    }

    func testRunningInAPaneInCopyModeLeavesTheModeBeforeClearingThePrompt() async throws {
        let transport = Self.modeTransport()
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        _ = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        let sent = await inputLines(transport, from: start)
        XCTAssertEqual(sent.first, Self.leaveMode, "cleared the prompt in the mode: \(sent)")
        XCTAssertGreaterThan(sent.count, 1, "nothing was typed after leaving the mode")
    }

    func testKeysToAPaneInCopyModeLeaveTheModeFirst() async throws {
        let transport = Self.modeTransport()
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        let error = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertNil(error)
        let sent = await inputLines(transport, from: start)
        XCTAssertEqual(sent.first, Self.leaveMode, "sent the keys to the mode: \(sent)")
        XCTAssertGreaterThan(sent.count, 1, "Enter never went after leaving the mode")
    }

    func testAPaneNotInAModeIsLeftAlone() async throws {
        let transport = Self.modeTransport(inMode: false)
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        _ = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        let left = await inputLines(transport, from: start).filter { $0.hasPrefix("copy-mode") }
        XCTAssertEqual(left, [])
    }

    func testAModeThatWontLeaveRefusesAndSendsNothing() async throws {
        let transport = Self.modeTransport(leaves: false)
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let start = await transport.lines.count
        let keys = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertEqual(keys, .failed(Self.stuckMessage))
        let ran = await failure { _ = try await control.runCommand("echo x", pane: "%0", budget: .seconds(115)) }
        XCTAssertEqual(ran, .failed(Self.stuckMessage))
        let sent = await inputLines(transport, from: start).filter { !$0.hasPrefix("copy-mode") }
        XCTAssertEqual(sent, [], "input went to a pane still in a mode")
    }
}

/// Whether the fake pane is in a mode; the transport's script runs off the main actor.
private final class ModeState: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(inMode: Bool) { value = inMode }
    var inMode: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
