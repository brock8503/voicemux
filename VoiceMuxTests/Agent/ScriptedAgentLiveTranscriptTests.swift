import XCTest
@testable import VoiceMux

/// The scripted transport's live text: tentative user lines, as voice conversations show them.
@MainActor final class ScriptedAgentLiveTranscriptTests: XCTestCase {
    func testATentativeUserLineGrowsInPlaceAndSettles() async {
        let (session, _) = makeSession(script: AgentScript(steps: [.init(on: .start, emit: [
            .phase(.live),
            .user(text: "restart", final: false),
            .user(text: "restart the server", final: false),
            .user(text: "restart the server and check it")
        ])]))
        await launchLive(session, mode: .voice)
        XCTAssertEqual(session.transcript.count, 1, "\(session.transcript)")
        guard case .user(_, let text)? = session.transcript.first else { return XCTFail("\(session.transcript)") }
        XCTAssertEqual(text, "restart the server and check it")
    }

    func testEachSpokenLineIsItsOwnItem() async {
        let (session, _) = makeSession(script: AgentScript(steps: [.init(on: .start, emit: [
            .phase(.live),
            .user(text: "one", final: false),
            .user(text: "one"),
            .agent(text: "Done.", final: true),
            .user(text: "two", final: false)
        ])]))
        await launchLive(session, mode: .voice)
        XCTAssertEqual(session.transcript.map(\.plainText), ["one", "Done.", "two"])
    }
}
