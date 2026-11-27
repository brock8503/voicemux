import XCTest
@testable import VoiceMux

final class AgentDrawerAnnouncementsTests: XCTestCase {
    func testAnnouncesEachFinalAgentMessageOnce() {
        var transcript: [AgentTranscriptItem] = [
            .user(id: "u1", text: "what failed"),
            .agent(id: "a1", text: "Looking", isFinal: false),
        ]
        var announced: Set<String> = []
        XCTAssertEqual(AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: announced), [],
                       "a streaming reply was read out")

        transcript[1] = .agent(id: "a1", text: "Looking at the pane now.", isFinal: true)
        let first = AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: announced)
        XCTAssertEqual(first, [.init(id: "a1", text: "Looking at the pane now.")])
        announced.formUnion(first.map(\.id))

        transcript.append(.tool(AgentToolRecord(id: "t1", name: "read_pane", summary: "", status: .running)))
        transcript.append(.agent(id: "a2", text: "DrainTests failed.", isFinal: true))
        XCTAssertEqual(AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: announced),
                       [.init(id: "a2", text: "DrainTests failed.")])
    }

    func testSkipsEmptyFinalMessagesAndCollectsWhatWasSaidBefore() {
        let transcript: [AgentTranscriptItem] = [
            .agent(id: "a1", text: "Earlier.", isFinal: true),
            .agent(id: "a2", text: "  ", isFinal: true),
            .agent(id: "a3", text: "Still going", isFinal: false),
        ]
        XCTAssertEqual(AgentDrawerAnnouncements.finalMessageIDs(in: transcript), ["a1"])
        XCTAssertEqual(AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: ["a1"]), [])
    }
}
