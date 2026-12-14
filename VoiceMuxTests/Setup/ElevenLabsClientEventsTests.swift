import XCTest
@testable import VoiceMux

/// The sync turns on the agent's live user transcripts (`tentative_user_transcript`), which ElevenLabs sends only
/// when the agent lists them: without them a spoken line showed only once it was complete (user report, 2026-12-13).
final class ElevenLabsClientEventsTests: XCTestCase {
    private static let live = JSONValue.string("tentative_user_transcript")

    private static func agent(events: [String]?) -> [String: JSONValue] {
        var conversation: [String: JSONValue] = ["text_only": .bool(false)]
        if let events { conversation["client_events"] = .array(events.map(JSONValue.string)) }
        return ["conversation_config": .object(["conversation": .object(conversation)])]
    }

    func testAnEmptyListGetsTheLiveTranscripts() {
        XCTAssertEqual(ElevenLabsToolSync.clientEventsAddingLiveTranscripts(Self.agent(events: [])), [Self.live])
    }

    func testTheOtherEventsAreKeptInOrder() {
        let events = ElevenLabsToolSync.clientEventsAddingLiveTranscripts(
            Self.agent(events: ["audio", "interruption", "user_transcript", "agent_response"])
        )
        XCTAssertEqual(events, ["audio", "interruption", "user_transcript", "agent_response"].map(JSONValue.string)
            + [Self.live])
    }

    func testAnAgentThatHasThemAlreadyNeedsNoWrite() {
        let agent = Self.agent(events: ["audio", "tentative_user_transcript"])
        XCTAssertNil(ElevenLabsToolSync.clientEventsAddingLiveTranscripts(agent))
    }

    /// With no list to add to, nothing is written: one made up here could drop events the server sends by default.
    func testAnAgentWithoutAListIsLeftAlone() {
        XCTAssertNil(ElevenLabsToolSync.clientEventsAddingLiveTranscripts(Self.agent(events: nil)))
        XCTAssertNil(ElevenLabsToolSync.clientEventsAddingLiveTranscripts([:]))
    }

    func testApplyWritesTheListAloneAndAnAgentInSyncWritesNothing() async throws {
        let missing = Agent(events: ["audio"])
        let sync = ElevenLabsToolSync(http: missing, desired: [], catalogNames: [])
        let plan = try await sync.plan(agentID: "agent_1", apiKey: "k")
        XCTAssertFalse(plan.isInSync)
        _ = try await sync.apply(plan, agentID: "agent_1", apiKey: "k")
        XCTAssertEqual(missing.patches, [
            .object(["conversation_config": .object(["conversation": .object([
                "client_events": .array([.string("audio"), Self.live])
            ])])])
        ])

        let present = Agent(events: ["audio", "tentative_user_transcript"])
        let inSync = try await ElevenLabsToolSync(http: present, desired: [], catalogNames: [])
            .plan(agentID: "agent_1", apiKey: "k")
        XCTAssertTrue(inSync.isInSync)
    }

    /// An agent with `events` and no tools, in an empty workspace; records each PATCH body.
    private final class Agent: ElevenLabsToolSync.HTTP, @unchecked Sendable {
        private let lock = NSLock()
        private let events: [String]
        private(set) var patches: [JSONValue] = []

        init(events: [String]) { self.events = events }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let body: JSONValue = try lock.withLock {
                switch (request.httpMethod, url.path) {
                case ("GET", "/v1/convai/tools"): return .object(["tools": .array([]), "has_more": .bool(false)])
                case ("GET", _): return .object(ElevenLabsClientEventsTests.agent(events: events))
                case ("PATCH", _):
                    patches.append(try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.httpBody)))
                    return .object([:])
                default: return .object([:])
                }
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            return (try JSONEncoder().encode(body), try XCTUnwrap(response))
        }
    }
}
