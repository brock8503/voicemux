import XCTest
@testable import VoiceMux

/// The agent's replies in a voice conversation, shown as they are spoken.
@MainActor final class AgentReplyRevealTests: XCTestCase {
    private var time: TimeInterval = 0
    private var sent: [[AgentTranscriptItem]] = []

    private func makeReveal() -> AgentReplyReveal {
        let reveal = AgentReplyReveal(now: { [unowned self] in time }, ticks: false)
        reveal.onChange = { [unowned self] in sent.append($0) }
        return reveal
    }

    private func reply(_ text: String, final: Bool = true, id: String = "r1") -> [AgentHistoryEntry] {
        [
            AgentHistoryEntry(id: "u1", kind: .user("hello")),
            AgentHistoryEntry(id: id, kind: .agent(text, isFinal: final))
        ]
    }

    func testAReplyIsHeldUntilSpokenThenGrows() {
        let reveal = makeReveal()
        XCTAssertEqual(reveal.shown(reply("Hi there")), [
            AgentHistoryEntry(id: "u1", kind: .user("hello")),
            AgentHistoryEntry(id: "r1", kind: .agent("", isFinal: false))
        ])
        reveal.activityChanged(.speaking)
        time = 0.1
        reveal.tick()
        time = 0.2
        reveal.tick()
        XCTAssertEqual(sent, [[.agent(id: "r1", text: "Hi", isFinal: false)]], "only changes are sent")
        time = 1
        reveal.tick()
        XCTAssertEqual(sent.last, [.agent(id: "r1", text: "Hi there", isFinal: true)])
    }

    /// Alignment that comes before its reply's text is that reply's.
    func testAlignmentBeforeTheTextWaitsForIt() {
        let reveal = makeReveal()
        reveal.receive(AgentSpeechAlignment(evenly: "Hi there", secondsPerCharacter: 0.1))
        time = 0.35
        XCTAssertEqual(reveal.shown(reply("Hi there"))[1].kind, .agent("Hi there", isFinal: false))
        time = 0.8
        reveal.tick()
        XCTAssertEqual(sent.last, [.agent(id: "r1", text: "Hi there", isFinal: true)])
    }

    func testTheUserCuttingInCutsTheReply() {
        let reveal = makeReveal()
        _ = reveal.shown(reply("Hi there friend"))
        reveal.receive(AgentSpeechAlignment(evenly: "Hi there friend", secondsPerCharacter: 0.1))
        time = 0.1
        reveal.interrupt()
        XCTAssertEqual(sent.last, [.agent(id: "r1", text: "Hi", isFinal: true)])
        time = 5
        reveal.tick()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(reveal.shown(reply("Hi th"))[1].kind, .agent("Hi th", isFinal: true), "the correction shows")
    }

    /// The voice stopping shows the rest of a reply that has no alignment.
    func testTheVoiceStoppingShowsTheRest() {
        let reveal = makeReveal()
        reveal.activityChanged(.speaking)
        _ = reveal.shown(reply("Hi there friend"))
        time = 0.1
        reveal.activityChanged(.listening)
        XCTAssertEqual(sent.last, [.agent(id: "r1", text: "Hi there friend", isFinal: true)])
    }

    /// The next reply's alignment isn't given to a reply whose voice has stopped.
    func testAlignmentAfterAReplyEndsWaitsForTheNext() {
        let reveal = makeReveal()
        reveal.activityChanged(.speaking)
        _ = reveal.shown(reply("One"))
        reveal.activityChanged(.listening)
        reveal.receive(AgentSpeechAlignment(evenly: "Two", secondsPerCharacter: 1))
        time = 1.5
        let both = reply("One") + [AgentHistoryEntry(id: "r2", kind: .agent("Two", isFinal: true))]
        XCTAssertEqual(reveal.shown(both)[2].kind, .agent("Two", isFinal: false))
        time = 3
        reveal.tick()
        XCTAssertEqual(sent.last, [.agent(id: "r2", text: "Two", isFinal: true)])
    }
}
