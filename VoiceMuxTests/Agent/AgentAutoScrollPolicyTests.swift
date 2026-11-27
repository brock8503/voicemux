import XCTest
@testable import VoiceMux

final class AgentAutoScrollPolicyTests: XCTestCase {
    func testFollowsWhenNearBottom() {
        XCTAssertTrue(AgentAutoScrollPolicy.shouldFollow(isNearBottom: true, newItemIsFromUser: false))
    }

    func testDoesNotFollowWhenUserScrolledUp() {
        XCTAssertFalse(AgentAutoScrollPolicy.shouldFollow(isNearBottom: false, newItemIsFromUser: false))
    }

    func testFollowsWhenUserSends() {
        XCTAssertTrue(AgentAutoScrollPolicy.shouldFollow(isNearBottom: false, newItemIsFromUser: true))
    }

    private let earlier: [AgentTranscriptItem] = [
        .user(id: "u1", text: "go"),
        .agent(id: "a1", text: "On it.", isFinal: true),
    ]
    private var earlierIDs: Set<String> { ["u1", "a1"] }

    func testAnEmptyStreamingPlaceholderIsNothingNew() {
        let transcript = earlier + [.agent(id: "a2", text: "", isFinal: false)]
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: false), .nothingNew)
        XCTAssertEqual(AgentAutoScrollPolicy.shownIDs(transcript), ["u1", "a1"])
    }

    func testThePlaceholderCountsOnceItHasText() {
        let transcript = earlier + [.agent(id: "a2", text: "Late", isFinal: false)]
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: false), .unseen)
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: true), .follow)
    }

    func testAnItemInsertedBeforeTheLastIsUnseenWhenScrolledUp() {
        let tool = AgentTranscriptItem.tool(AgentToolRecord(id: "t1", name: "read_pane", summary: "", status: .running))
        let transcript = [earlier[0], tool, earlier[1]]
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: false), .unseen)
    }

    func testAChangeInPlaceIsNothingNew() {
        let transcript = [earlier[0], .agent(id: "a1", text: "On it. Done.", isFinal: true)]
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: false), .nothingNew)
    }

    func testWhatTheUserSendsAlwaysFollows() {
        let transcript = earlier + [.user(id: "u2", text: "and then?")]
        XCTAssertEqual(AgentAutoScrollPolicy.arrival(in: transcript, seen: earlierIDs, isFollowing: false), .follow)
    }
}
