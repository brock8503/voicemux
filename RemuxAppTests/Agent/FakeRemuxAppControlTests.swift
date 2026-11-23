import XCTest
@testable import Remux

@MainActor
final class FakeRemuxAppControlTests: XCTestCase {
    func testRecordsCallsAndThrowsConfiguredError() async throws {
        let fake = FakeRemuxAppControl()
        try fake.typeText("ls -la", submit: true)
        _ = try await fake.readPane(nil, lines: 40)
        XCTAssertEqual(fake.calls, ["typeText(ls -la, submit: true)", "readPane(nil, lines: 40)"])

        fake.errors["openSession"] = AgentControlError.noTerminal
        do {
            try await fake.openSession(server: "mac-mini", session: "logs")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .noTerminal)
        }
        XCTAssertEqual(fake.calls.last, "openSession(mac-mini, logs)")
    }
}
