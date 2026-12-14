import XCTest
@testable import VoiceMux

/// Each request carries its step as a property within the app, for the UI tests' fake API, and never as a header.
/// The fake once told a save's check from the page's own reads by a 2 s clock, so a quick edit saved with no
/// conflict.
final class ElevenLabsAPIStepTagTests: XCTestCase {
    private final class Capture: ElevenLabsToolSync.HTTP, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [URLRequest] = []

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { requests.append(request) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("{}".utf8), response)
        }
    }

    func testARequestCarriesItsStepButSendsNoMoreHeaders() async throws {
        let capture = Capture()
        _ = try await ElevenLabsAPI(http: capture).send(.checkAgent, "GET", "/v1/convai/agents/agent_x", "key")
        let request = try XCTUnwrap(capture.requests.first)
        XCTAssertEqual(
            URLProtocol.property(forKey: ElevenLabsAPI.stepProperty, in: request) as? String,
            ElevenLabsToolSync.Step.checkAgent.rawValue
        )
        XCTAssertEqual(Set(request.allHTTPHeaderFields?.keys.map { $0 } ?? []), ["xi-api-key", "Accept"])
    }
}
