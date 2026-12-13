import XCTest
@testable import VoiceMux

/// The session's phase line names the phase's case, never a failure's message: the SDK passes on the server's
/// words, which can echo a key.
@MainActor
final class AgentPhaseLogTests: XCTestCase {
    private static let marker = "sk_marker_7f3a"

    override func setUp() {
        super.setUp()
        VoiceMuxLogger.shared.store.clear()
    }

    private func logText() -> String {
        let store = VoiceMuxLogger.shared.store
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    func testAFailedPhaseLogsItsCaseButNotItsMessage() async {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, emit: [.phase(.failed(message: "Authentication failed: key \(Self.marker) revoked"))])
        ])
        let (session, _) = makeSession(script: script)
        await launchLive(session)
        await session.send("go")
        let failed = await agentWaitUntil { if case .failed = session.phase { true } else { false } }
        XCTAssertTrue(failed, "\(session.phase)")

        let log = logText()
        XCTAssertTrue(log.contains("phase=failed"), "no failed phase line")
        XCTAssertFalse(log.contains(Self.marker), "the failure's message was logged")
    }
}
