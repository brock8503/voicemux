import XCTest
@testable import VoiceMux

/// Every conversation, text or voice, is told the style instruction first once it is live: before the text
/// conversation it carries on and before any screen update.
@MainActor final class AgentStyleInstructionTests: XCTestCase {
    private let style = AgentStyleInstruction.text

    private func makeSession(_ count: Int) -> (AgentSession, [ScriptedAgentTransport]) {
        let transports = (0..<count).map { _ in ScriptedAgentTransport(script: .echo) }
        var next = 0
        let session = AgentSession(
            transportFactory: {
                defer { next += 1 }
                return transports[next]
            },
            contextProvider: { [:] }
        )
        return (session, transports)
    }

    func testATextConversationIsToldTheStyleFirst() async {
        let (session, transports) = makeSession(1)
        await launchLive(session, mode: .text)
        let told = await agentWaitUntil { !transports[0].contextUpdates.isEmpty }
        XCTAssertTrue(told, "\(transports[0].log)")
        XCTAssertEqual(transports[0].contextUpdates, [style])
    }

    func testAVoiceConversationIsToldTheStyleFirst() async {
        let (session, transports) = makeSession(1)
        await launchLive(session, mode: .voice)
        let told = await agentWaitUntil { !transports[0].contextUpdates.isEmpty }
        XCTAssertTrue(told, "\(transports[0].log)")
        XCTAssertEqual(transports[0].contextUpdates, [style])
    }

    /// A screen update pushed the moment the conversation is live still goes after the style.
    func testTheStylePrecedesAScreenUpdatePushedAsItGoesLive() async {
        let (session, transports) = makeSession(1)
        await launchLive(session)
        await session.pushContext("User switched to session base.")
        XCTAssertEqual(transports[0].contextUpdates, [style, "User switched to session base."])
    }

    func testTheStylePrecedesTheCarriedTextConversation() async {
        let (session, transports) = makeSession(2)
        await launchLive(session)
        await session.send("hello")
        _ = await agentWaitUntil { session.transcript.last?.plainText == "echo: hello" }

        await session.launch(mode: .voice, presentation: .voice)

        let told = await agentWaitUntil { transports[1].contextUpdates.count == 2 }
        XCTAssertTrue(told, "\(transports[1].log)")
        XCTAssertEqual(transports[1].contextUpdates.first, style)
        XCTAssertTrue(transports[1].contextUpdates.last?.hasSuffix("Agent: echo: hello") == true,
                      "\(transports[1].contextUpdates)")
    }

    func testANewConversationIsToldTheStyleAgain() async {
        let (session, transports) = makeSession(2)
        await launchLive(session)
        await session.end()
        await launchLive(session)
        let told = await agentWaitUntil { !transports[1].contextUpdates.isEmpty }
        XCTAssertTrue(told, "\(transports[1].log)")
        XCTAssertEqual(transports[0].contextUpdates, [style])
        XCTAssertEqual(transports[1].contextUpdates, [style])
    }
}
