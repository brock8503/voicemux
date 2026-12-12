import XCTest
@testable import VoiceMux

/// How much of a spoken reply shows as its voice goes on.
final class AgentReplyPacerTests: XCTestCase {
    private let reply = "Hi there friend"

    private func even(_ text: String, _ seconds: TimeInterval = 0.1) -> AgentSpeechAlignment {
        AgentSpeechAlignment(evenly: text, secondsPerCharacter: seconds)
    }

    func testWordsFollowTheAudioAlignment() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 10)
        pacer.receive(even(reply), at: 10)
        XCTAssertEqual(pacer.shown(at: 9.99).text, "")
        XCTAssertEqual(pacer.shown(at: 10.05).text, "Hi")
        XCTAssertEqual(pacer.shown(at: 10.35).text, "Hi there")
        XCTAssertFalse(pacer.shown(at: 10.35).isFinal)
        XCTAssertEqual(pacer.shown(at: 11.45).text, reply)
        XCTAssertTrue(pacer.shown(at: 11.45).isFinal)
        XCTAssertEqual(pacer.source, .alignment)
    }

    /// The SDK's chunks give each character as an element, with start times from the chunk's start.
    func testTheSDKsAlignmentReadsPerCharacter() {
        let alignment = AgentSpeechAlignment(chars: ["H", "i"], startTimesMs: [0, 120], durationsMs: [120, 80])
        XCTAssertEqual(alignment.characterStarts, [0, 0.12])
        XCTAssertEqual(alignment.duration, 0.2, accuracy: 0.0001)
    }

    /// A chunk that comes while the one before is still playing is heard after it.
    func testAChunkPlaysAfterTheOneBefore() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        pacer.receive(even("Hi there "), at: 0)
        pacer.receive(even("friend"), at: 0.2)
        XCTAssertEqual(pacer.shown(at: 0.85).text, "Hi there")
        XCTAssertEqual(pacer.shown(at: 0.95).text, reply)
    }

    /// Text that comes ahead of the voice waits for it.
    func testTextAheadOfTheVoiceIsHeld() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        XCTAssertEqual(pacer.shown(at: 1).text, "")
        pacer.startSpeaking(at: 1)
        XCTAssertEqual(pacer.shown(at: 1).text, "")
        XCTAssertEqual(pacer.shown(at: 1.1).text, "Hi")
        XCTAssertEqual(pacer.shown(at: 1.3).text, "Hi there")
        XCTAssertEqual(pacer.shown(at: 2).text, reply)
        XCTAssertEqual(pacer.source, .estimate)
    }

    /// A reply the agent is never heard starting shows at the estimate from a while after its text came.
    func testAReplyNeverHeardStartingShowsAfterAWait() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        XCTAssertEqual(pacer.shown(at: AgentReplyPacer.speechWait).text, "")
        XCTAssertEqual(pacer.shown(at: AgentReplyPacer.speechWait + 0.1).text, "Hi")
    }

    /// Words the voice has reached but the stream hasn't sent yet don't show.
    func testTheVoiceNeverShowsPastTheStream() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: "Hi the", isFinal: false, at: 0)
        pacer.receive(even(reply), at: 0)
        XCTAssertEqual(pacer.shown(at: 1).text, "Hi the")
        XCTAssertFalse(pacer.shown(at: 1).isFinal)
        pacer.receive(text: reply, isFinal: true, at: 1)
        XCTAssertEqual(pacer.shown(at: 1.2).text, reply)
        XCTAssertEqual(pacer.source, .alignment)
        XCTAssertEqual(pacer.counts.parts, 1)
    }

    func testStreamedPartsAreTheSourceWithoutAlignment() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: "Hi", isFinal: false, at: 0)
        pacer.receive(text: "Hi there", isFinal: false, at: 0.1)
        pacer.receive(text: reply, isFinal: true, at: 0.2)
        XCTAssertEqual(pacer.source, .parts)
        XCTAssertEqual(pacer.counts.parts, 2)
    }

    /// Once the voice has stopped, the rest of the reply shows.
    func testTheEndOfTheSpeechShowsTheRest() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        pacer.startSpeaking(at: 0)
        pacer.endSpeaking(at: 0.2)
        XCTAssertEqual(pacer.shown(at: 0.2).text, reply)
        XCTAssertTrue(pacer.shown(at: 0.2).isFinal)
    }

    /// The end of the speech doesn't skip aligned audio still to play.
    func testTheEndOfTheSpeechWaitsForAlignedAudio() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        pacer.receive(even(reply), at: 0)
        pacer.endSpeaking(at: 0.5)
        XCTAssertEqual(pacer.shown(at: 0.5).text, "Hi there")
        XCTAssertEqual(pacer.shown(at: 1.5).text, reply)
    }

    /// The user cutting in leaves the reply where the voice stopped, and the server's correction replaces it.
    func testAnInterruptionCutsTheReplyWhereTheVoiceStopped() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        pacer.receive(even(reply), at: 0)
        pacer.interrupt(at: 0.35)
        XCTAssertEqual(pacer.shown(at: 0.35).text, "Hi there")
        XCTAssertTrue(pacer.shown(at: 0.35).isFinal)
        XCTAssertEqual(pacer.shown(at: 5).text, "Hi there", "the cut reply grew after the interruption")
        pacer.receive(text: "Hi there fr", isFinal: true, at: 0.6)
        XCTAssertEqual(pacer.shown(at: 0.6).text, "Hi there fr")
        XCTAssertEqual(pacer.counts.corrections, 1)
        XCTAssertTrue(pacer.isInterrupted)
    }

    /// A reply already shown whole isn't cut by a later interruption.
    func testAnInterruptionAfterTheReplyLeavesItWhole() {
        var pacer = AgentReplyPacer()
        pacer.receive(text: reply, isFinal: true, at: 0)
        pacer.startSpeaking(at: 0)
        pacer.interrupt(at: 3)
        XCTAssertEqual(pacer.shown(at: 3).text, reply)
        XCTAssertFalse(pacer.isInterrupted)
    }
}
