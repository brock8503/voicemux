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

    /// A paced reply shows nothing before its voice, and the user cutting in leaves it where the voice stopped.
    func testAPacedReplyIsCutWhereTheVoiceStopped() async {
        let reply = "Hi there friend, the server is back up."
        var script = AgentScript(steps: [.init(on: .start, emit: [
            .phase(.live),
            .agent(text: reply, final: true),
            .delay(milliseconds: 100),
            .activity(.speaking),
            .speech(text: reply, msPerCharacter: 40),
            .delay(milliseconds: 250),
            .cutIn,
            .activity(.listening)
        ])])
        script.paceReplies = true
        let (session, _) = makeSession(script: script)
        await launchLive(session, mode: .voice)
        guard case .agent(_, let text, let isFinal)? = session.transcript.last else {
            return XCTFail("\(session.transcript)")
        }
        XCTAssertTrue(isFinal)
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(reply.hasPrefix(text) && text.count < reply.count, text)
    }

    /// Without pacing, as in a text conversation, a reply shows whole at once.
    func testATextConversationShowsTheReplyWhole() async {
        var script = AgentScript(steps: [.init(on: .start, emit: [.phase(.live), .agent(text: "Whole.", final: true)])])
        script.paceReplies = true
        let (session, _) = makeSession(script: script)
        await launchLive(session, mode: .text)
        XCTAssertEqual(session.transcript.map(\.plainText), ["Whole."])
    }
}
