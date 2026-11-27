import XCTest
@testable import VoiceMux

final class AgentSecretRedactorTests: XCTestCase {
    private let redactor = AgentSecretRedactor()

    private func assertScrub(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(redactor.scrub(input), expected, file: file, line: line)
    }

    // MARK: No false positives

    func testGitStatusUnchanged() {
        let text = """
        On branch feature/voice-agent
        Your branch is ahead of 'origin/feature/voice-agent' by 2 commits.

        Changes not staged for commit:
        \tmodified:   VoiceMuxApp/Sources/Agent/Tools/VoiceMuxToolRouter.swift

        Untracked files:
        \tVoiceMuxAppTests/Agent/AgentSecretRedactorTests.swift

        """
        XCTAssertEqual(redactor.scrub(text), text)
    }

    func testGitLogOnelineUnchanged() {
        let text = """
        9c90337c feat(agent): tool router with approval tiers
        4af03aed feat(tmux): refuse command-embedding and layout commands in the escape hatch
        e8181cc9 feat(agent): app control protocol and fake
        """
        XCTAssertEqual(redactor.scrub(text), text)
    }

    func testXcodebuildOutputUnchanged() {
        let text = """
        Test Case '-[VoiceMuxTests.VoiceMuxToolRouterTests testApproval]' passed (0.004 seconds).
        CompileSwift normal arm64 /Users/me/Development/remux/VoiceMuxApp/Sources/Agent/Tools/VoiceMuxToolRouter.swift
        SwiftDriver VoiceMux normal arm64 com.apple.xcode.tools.swift.compiler (in target 'VoiceMux' from project 'VoiceMux')
        ** TEST SUCCEEDED **
        """
        XCTAssertEqual(redactor.scrub(text), text)
    }

    func testSSHFingerprintUnchanged() {
        let text = "256 SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s host (ED25519)"
        XCTAssertEqual(redactor.scrub(text), text)
    }

    func testCommitSHAAndUUIDUnchanged() {
        let text = "commit 9c90337c0a1b2c3d4e5f60718293a4b5c6d7e8f9\n1A31EC11-CEF5-4238-8055-49E855536CB9"
        XCTAssertEqual(redactor.scrub(text), text)
    }

    // MARK: Performance and shared vectors

    func testFourKilobytesScrubsQuickly() {
        let line = "drwxr-xr-x  5 me staff  160 Nov 22 10:00 Sources and some ordinary build output\n"
        var text = ""
        while text.utf8.count < 4096 { text += line }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = redactor.scrub(text) }
        XCTAssertLessThan(elapsed, .milliseconds(50))
    }

    func testAdversarialInputsScrubQuickly() {
        let inputs: [String: String] = [
            "hyphen runs": String(repeating: "a-", count: 2048),
            "dot runs": String(repeating: "a.", count: 2048),
            "key repeats": String(repeating: "-key", count: 1024),
            "token repeats": String(repeating: "token-", count: 683),
            "begin repeats": String(repeating: "-----BEGIN ", count: 373),
            "private key begin repeats": String(repeating: "-----BEGIN RSA PRIVATE KEY-----", count: 132),
            "jwt prefix repeats": String(repeating: "eyJ-", count: 1024),
            "sk repeats": String(repeating: "sk-", count: 1365),
            "assignment repeats": String(repeating: "password=", count: 455),
            "json repeats": String(repeating: "\"password\": \"", count: 315),
            "url repeats": String(repeating: "://a:", count: 820),
            "escape runs": "\"password\": \"" + String(repeating: "\\", count: 2000),
            "private key end repeats": String(repeating: "-----END RSA PRIVATE KEY-----", count: 141),
            "private key begin and end": String(repeating: "-----BEGIN PRIVATE KEY-----x-----END PRIVATE KEY-----", count: 77),
            "orphan end after long body": String(repeating: "A", count: 4000) + "-----END PRIVATE KEY-----",
            "near-miss end lines": String(repeating: "-----END RSA PRIVATE KE", count: 178),
        ]
        let clock = ContinuousClock()
        for (name, input) in inputs {
            let elapsed = clock.measure { _ = redactor.scrub(input) }
            XCTAssertLessThan(elapsed, .milliseconds(50), name)
        }
    }

    private struct Vector: Decodable {
        let name: String
        let input: String
        let expected: String
    }

    /// The vectors in `tools/voicemux-mcp/test/redaction-vectors.json`, which the host MCP server's redactor passes too.
    func testRedactorPassesSharedVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "redaction-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(vectors.count, 71, "the bundle holds the host server's vectors")
        for vector in vectors {
            XCTAssertEqual(redactor.scrub(vector.input), vector.expected, vector.name)
        }
    }
}
