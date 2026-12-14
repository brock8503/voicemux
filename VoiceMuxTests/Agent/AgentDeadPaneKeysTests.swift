import XCTest
@testable import VoiceMux

/// Keys sent to a dead pane say its program exited, as typed text does. send_keys answered ok before: its sends
/// weren't awaited, so tmux refusing them went unseen (live pass 2, 2026-12-13).
extension AgentDeadPaneInputTests {
    private static var enter: AgentKey { AgentKey(base: .enter, control: false, meta: false, shift: false) }

    func testKeysToADeadPaneSayItsProgramExited() async throws {
        let (control, window) = try await makeControl(dead: "1")
        defer { window.isHidden = true }
        let error = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertEqual(error, .failed(Self.deadMessage))
    }

    func testKeysALivePaneRefusesSayTheyWerentSent() async throws {
        let (control, window) = try await makeControl(dead: "0")
        defer { window.isHidden = true }
        let error = await failure { try await control.sendKeys([Self.enter], pane: "%0") }
        XCTAssertEqual(error, .failed("Couldn't send keys."))
    }
}
