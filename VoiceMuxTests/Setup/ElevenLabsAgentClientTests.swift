import Foundation
import XCTest
@testable import VoiceMux

/// One agent kept in memory. A PATCH merges its body into the agent and publishes a new version, as ElevenLabs
/// does; `replacesPrompt` makes it replace the prompt object instead, losing what the body leaves out.
final class FakeElevenLabsAgent: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    struct Recorded: Equatable {
        let method: String
        let path: String
        let host: String?
        let keyHeader: String?
        let body: JSONValue?
    }

    private let lock = NSLock()
    var agent: JSONValue
    var requests: [Recorded] = []
    var replacesPrompt = false
    var emptyPatchAnswers = false
    var failPatch: Int?
    var failRead: Int?
    private var version = 1

    init(prompt: String = "Be brief.", firstMessage: String = "Ready.", toolIDs: [String] = ["tool_a", "tool_b"]) {
        agent = .object([
            "agent_id": .string("agent_1"),
            "name": .string("VoiceMux"),
            "version_id": .string("v1"),
            "metadata": .object(["updated_at_unix_secs": .number(1_000)]),
            "conversation_config": .object(["agent": .object([
                "first_message": .string(firstMessage),
                "language": .string("en"),
                "prompt": .object([
                    "prompt": .string(prompt), "llm": .string("gemini-2.0-flash"),
                    "tool_ids": .array(toolIDs.map(JSONValue.string))
                ])
            ])])
        ])
    }

    var patches: [JSONValue] { lock.withLock { requests.filter { $0.method == "PATCH" }.compactMap(\.body) } }

    /// Someone else changes the agent, as the dashboard would.
    func changeElsewhere(prompt: String) {
        lock.withLock { publish(merge(agent, prompt: ["prompt": .string(prompt)])) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            let url = try XCTUnwrap(request.url)
            let body = request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            let method = request.httpMethod ?? "GET"
            requests.append(Recorded(
                method: method, path: url.path, host: url.host,
                keyHeader: request.value(forHTTPHeaderField: "xi-api-key"), body: body
            ))
            func answer(_ value: JSONValue, status: Int = 200) -> (Data, HTTPURLResponse) {
                (value.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            switch method {
            case "GET":
                if let failRead { return answer(.object([:]), status: failRead) }
                return answer(agent)
            case "PATCH":
                if let failPatch { return answer(.object([:]), status: failPatch) }
                publish(apply(try XCTUnwrap(body)))
                return answer(emptyPatchAnswers ? .object([:]) : agent)
            default:
                return answer(.object([:]), status: 405)
            }
        }
    }

    private func publish(_ next: JSONValue) {
        version += 1
        guard case .object(var object) = next else { return }
        object["version_id"] = .string("v\(version)")
        object["metadata"] = .object(["updated_at_unix_secs": .number(Double(1_000 + version))])
        agent = .object(object)
    }

    private func apply(_ body: JSONValue) -> JSONValue {
        guard case .object(let top) = body, case .object(let config) = top["conversation_config"],
              case .object(let edit) = config["agent"] else { return agent }
        var next = agent
        if case .object(let prompt) = edit["prompt"] {
            next = replacesPrompt ? replacing(next, prompt: prompt) : merge(next, prompt: prompt)
        }
        if let first = edit["first_message"] { next = setting(next, "first_message", first) }
        return next
    }

    private func agentConfig(_ value: JSONValue) -> [String: JSONValue] {
        guard case .object(let top) = value, case .object(let config) = top["conversation_config"],
              case .object(let agent) = config["agent"] else { return [:] }
        return agent
    }

    private func setting(_ value: JSONValue, _ key: String, _ field: JSONValue) -> JSONValue {
        guard case .object(var top) = value else { return value }
        var agent = agentConfig(value)
        agent[key] = field
        top["conversation_config"] = .object(["agent": .object(agent)])
        return .object(top)
    }

    private func merge(_ value: JSONValue, prompt: [String: JSONValue]) -> JSONValue {
        guard case .object(var current) = agentConfig(value)["prompt"] ?? .object([:]) else { return value }
        current.merge(prompt) { _, new in new }
        return setting(value, "prompt", .object(current))
    }

    private func replacing(_ value: JSONValue, prompt: [String: JSONValue]) -> JSONValue {
        setting(value, "prompt", .object(prompt))
    }
}

final class ElevenLabsAgentClientTests: XCTestCase {
    private func client(_ fake: FakeElevenLabsAgent) -> ElevenLabsAgentClient { ElevenLabsAgentClient(http: fake) }

    func testLoadReadsThePromptFirstMessageNameVersionAndTools() async throws {
        let fake = FakeElevenLabsAgent()
        let loaded = try await client(fake).load(agentID: "agent_1", apiKey: "sk_key")
        XCTAssertEqual(loaded, ElevenLabsAgentSettings(
            name: "VoiceMux", prompt: "Be brief.", firstMessage: "Ready.",
            updatedAt: Date(timeIntervalSince1970: 1_000), versionID: "v1", toolIDs: ["tool_a", "tool_b"]
        ))
        XCTAssertEqual(fake.requests, [.init(
            method: "GET", path: "/v1/convai/agents/agent_1", host: "api.elevenlabs.io", keyHeader: "sk_key", body: nil
        )])
    }

    func testSaveSendsOnlyTheChangedFieldsAndNeverTheTools() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        let outcome = try await api.save(prompt: "Be briefer.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k")
        XCTAssertEqual(fake.patches, [.object(["conversation_config": .object(["agent": .object([
            "prompt": .object(["prompt": .string("Be briefer.")])
        ])])])])
        guard case .saved(let saved, let restored) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(restored)
        XCTAssertEqual(saved.prompt, "Be briefer.")
        XCTAssertEqual(saved.toolIDs, ["tool_a", "tool_b"])
        XCTAssertEqual(saved.versionID, "v2", "the saved version is the new baseline")
    }

    func testSaveOfTheFirstMessageAloneLeavesThePromptOut() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        _ = try await api.save(prompt: "Be brief.", firstMessage: "", over: loaded, agentID: "agent_1", apiKey: "k")
        XCTAssertEqual(fake.patches, [.object(["conversation_config": .object(["agent": .object([
            "first_message": .string("")
        ])])])])
    }

    func testSaveWithNothingChangedWritesNothing() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        let outcome = try await api.save(prompt: "Be brief.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k")
        XCTAssertEqual(outcome, .saved(loaded, restoredTools: false))
        XCTAssertTrue(fake.patches.isEmpty)
    }

    func testAgentChangedSinceItWasLoadedIsAConflictAndWritesNothing() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        fake.changeElsewhere(prompt: "Changed in the dashboard.")
        let outcome = try await api.save(prompt: "Mine.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k")
        guard case .conflict(let current) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(current.prompt, "Changed in the dashboard.")
        XCTAssertTrue(fake.patches.isEmpty)
    }

    func testOverwriteSavesOverTheOtherChange() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        fake.changeElsewhere(prompt: "Changed in the dashboard.")
        let outcome = try await api.save(prompt: "Mine.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k", overwrite: true)
        guard case .saved(let saved, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(saved.prompt, "Mine.")
        XCTAssertEqual(fake.patches.count, 1)
    }

    func testToolsLostBySaveArePutBack() async throws {
        let fake = FakeElevenLabsAgent()
        fake.replacesPrompt = true
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        let outcome = try await api.save(prompt: "Mine.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k")
        guard case .saved(let saved, let restored) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(restored)
        XCTAssertEqual(saved.toolIDs, ["tool_a", "tool_b"])
        XCTAssertEqual(saved.prompt, "Mine.")
        XCTAssertEqual(fake.patches.last, .object(["conversation_config": .object(["agent": .object([
            "prompt": .object([
                "prompt": .string("Mine."), "tool_ids": .array([.string("tool_a"), .string("tool_b")])
            ])
        ])])]))
    }

    func testAnEmptySaveAnswerIsFollowedByARead() async throws {
        let fake = FakeElevenLabsAgent()
        fake.emptyPatchAnswers = true
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        let outcome = try await api.save(prompt: "Mine.", firstMessage: "Ready.", over: loaded,
                                         agentID: "agent_1", apiKey: "k")
        guard case .saved(let saved, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(saved.versionID, "v2")
        let again = try await api.save(prompt: "Mine again.", firstMessage: "Ready.", over: saved,
                                       agentID: "agent_1", apiKey: "k")
        guard case .saved = again else { return XCTFail("the app's own save came back as a conflict: \(again)") }
    }

    func testFailuresNameTheStepAndStatus() async throws {
        let fake = FakeElevenLabsAgent()
        let api = client(fake)
        let loaded = try await api.load(agentID: "agent_1", apiKey: "k")
        fake.failPatch = 403
        do {
            _ = try await api.save(prompt: "Mine.", firstMessage: "Ready.", over: loaded,
                                   agentID: "agent_1", apiKey: "k")
            XCTFail("saved")
        } catch {
            XCTAssertEqual(error as? ElevenLabsToolSync.Failure, .http(.saveAgent, status: 403))
        }
        fake.failRead = 401
        do {
            _ = try await api.load(agentID: "agent_1", apiKey: "k")
            XCTFail("loaded")
        } catch {
            XCTAssertEqual(error as? ElevenLabsToolSync.Failure, .http(.readAgent, status: 401))
        }
    }

    func testAnAgentIDThatCouldLeadElsewhereIsRefusedBeforeAnyRequest() async throws {
        let fake = FakeElevenLabsAgent()
        do {
            _ = try await client(fake).load(agentID: "../../v1/user", apiKey: "k")
            XCTFail("loaded")
        } catch {
            XCTAssertEqual(error as? ElevenLabsToolSync.Failure, .invalidAgentID)
        }
        XCTAssertTrue(fake.requests.isEmpty)
    }
}
