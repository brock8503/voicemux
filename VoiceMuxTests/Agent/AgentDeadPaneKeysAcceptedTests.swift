import XCTest
@testable import VoiceMux

/// tmux 3.8 takes send-keys to a dead pane without an error and drops the keys, so waiting for tmux to refuse them
/// never says the pane is dead: send_keys asks first, and sends nothing to a dead pane (live pass, 2026-12-13).
extension AgentDeadPaneInputTests {
    private static var enter: AgentKey { AgentKey(base: .enter, control: false, meta: false, shift: false) }

    func testKeysToADeadPaneTmuxAcceptsSayItsProgramExitedAndSendNothing() async throws {
        let transport = Self.transport(dead: "1", acceptsKeys: true)
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.filter { $0.hasPrefix("send-keys") }.count
        let error = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertEqual(error, .failed(Self.deadMessage))
        let sentAfter = await transport.lines.filter { $0.hasPrefix("send-keys") }.count
        XCTAssertEqual(sentAfter, sentBefore, "keys went to the dead pane")
    }

    func testKeysToALivePaneStillGo() async throws {
        let transport = Self.transport(dead: "0", acceptsKeys: true)
        let (control, window) = try await makeControl(transport: transport)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.filter { $0.hasPrefix("send-keys") }.count
        let error = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertNil(error)
        let sentAfter = await transport.lines.filter { $0.hasPrefix("send-keys") }.count
        XCTAssertGreaterThan(sentAfter, sentBefore, "Enter never went to the live pane")
    }
}
