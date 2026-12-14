import XCTest
@testable import VoiceMux

@MainActor
final class FakeVoiceMuxAppControlTests: XCTestCase {
    func testRecordsCallsAndThrowsConfiguredError() async throws {
        let fake = FakeVoiceMuxAppControl()
        try await fake.typeText("ls -la", submit: true, pane: "%2")
        _ = try await fake.readPane(nil, lines: 40)
        XCTAssertEqual(fake.calls, ["typeText(ls -la, submit: true, pane: %2)", "readPane(nil, lines: 40)"])

        fake.errors["openSession"] = AgentControlError.noTerminal
        do {
            try await fake.openSession(server: "mac-mini", session: "logs")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .noTerminal)
        }
        XCTAssertEqual(fake.calls.last, "openSession(mac-mini, logs)")
    }

    func testRecordedCallsStayOnOneLine() async throws {
        let fake = FakeVoiceMuxAppControl()
        try await fake.typeText("a\nb\rc", submit: false, pane: nil)
        XCTAssertEqual(fake.calls, [#"typeText(a\nb\rc, submit: false, pane: nil)"#])
    }

    func testRecordsSendKeysInModifierOrder() async throws {
        let fake = FakeVoiceMuxAppControl()
        let keys = [
            AgentKey(base: .up, control: true, meta: true, shift: true),
            AgentKey(base: .character("c"), control: true, meta: false, shift: false),
            AgentKey(base: .function(5), control: false, meta: false, shift: false),
            AgentKey(base: .delete, control: false, meta: false, shift: false),
            AgentKey(base: .insert, control: false, meta: false, shift: false)
        ]
        try await fake.sendKeys(keys, pane: nil)
        XCTAssertEqual(fake.calls, ["sendKeys(C-M-S-Up C-c F5 Delete Insert, pane: nil)"])
    }
}
