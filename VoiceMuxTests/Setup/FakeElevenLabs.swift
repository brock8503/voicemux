import Foundation
import XCTest
@testable import VoiceMux

/// The agent and workspace-tool endpoints, kept in memory. Records every request.
final class FakeElevenLabs: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    struct Recorded: Equatable {
        let method: String
        let path: String
        let url: String
        let host: String?
        let keyHeader: String?
        let body: JSONValue?
    }

    private let lock = NSLock()
    var agent: [String: JSONValue]
    var workspace: [String: [String: JSONValue]]
    var requests: [Recorded] = []
    /// Cursors handed out on successive listings; a listing with one says there is more.
    var pages: [String] = []
    var failAgentPatches: Int?
    var failAgentRead: (Int, String)?
    var networkError: URLError?
    private var nextID = 1

    init(agent: [String: JSONValue], workspace: [String: [String: JSONValue]]) {
        self.agent = agent
        self.workspace = workspace
    }

    var writes: [Recorded] { requests.filter { $0.method != "GET" } }

    var agentPromptPatches: [[String: JSONValue]] {
        writes.filter { $0.method == "PATCH" && $0.path.hasPrefix("/v1/convai/agents/") }.compactMap { request in
            guard case .object(let body) = request.body,
                  case .object(let config) = body["conversation_config"],
                  case .object(let agent) = config["agent"],
                  case .object(let prompt) = agent["prompt"] else { return nil }
            return prompt
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock { try handle(request) }
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path + (url.query.map { "?" + $0 } ?? "")
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let method = request.httpMethod ?? "GET"
        requests.append(Recorded(
            method: method, path: path, url: url.absoluteString, host: url.host,
            keyHeader: request.value(forHTTPHeaderField: "xi-api-key"), body: body
        ))
        if let networkError { throw networkError }
        func answer(_ value: JSONValue, status: Int = 200) -> (Data, HTTPURLResponse) {
            (value.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func config(_ body: JSONValue?) -> [String: JSONValue] {
            guard case .object(let object) = body, case .object(let config) = object["tool_config"] else { return [:] }
            return config
        }
        switch (method, url.path) {
        case ("GET", let p) where p.hasPrefix("/v1/convai/agents/"):
            if let (status, text) = failAgentRead {
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(text.utf8), response)
            }
            return answer(.object(agent))
        case ("GET", "/v1/convai/tools"):
            let tools = workspace.sorted { $0.key < $1.key }.map { id, config in
                JSONValue.object(["id": .string(id), "tool_config": .object(config)])
            }
            var page: [String: JSONValue] = ["tools": .array(tools), "has_more": .bool(false)]
            if !pages.isEmpty {
                page["has_more"] = .bool(true)
                page["next_cursor"] = .string(pages.removeFirst())
            }
            return answer(.object(page))
        case ("POST", "/v1/convai/tools"):
            let id = "tool_new\(nextID)"
            nextID += 1
            workspace[id] = config(body)
            return answer(.object(["id": .string(id)]))
        case ("PATCH", let p) where p.hasPrefix("/v1/convai/tools/"):
            workspace[url.lastPathComponent] = config(body)
            return answer(.object([:]))
        case ("PATCH", let p) where p.hasPrefix("/v1/convai/agents/"):
            if let status = failAgentPatches { return answer(.object([:]), status: status) }
            return answer(.object([:]))
        default:
            XCTFail("unexpected \(method) \(path)")
            return answer(.object([:]), status: 500)
        }
    }
}
