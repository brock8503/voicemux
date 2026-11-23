import XCTest
@testable import Remux

final class AgentSecretRedactorTests: XCTestCase {
    private let redactor = AgentSecretRedactor()

    private func assertScrub(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(redactor.scrub(input), expected, file: file, line: line)
    }

    func testAWSAccessKey() { assertScrub("id AKIAIOSFODNN7EXAMPLE ok", "id [redacted] ok") }
    func testAWSSecretAssignment() {
        assertScrub("aws_secret_access_key = wJalrXUtnFEMI/K7MDENG", "aws_secret_access_key = [redacted]")
    }
    func testGitHubTokens() {
        assertScrub("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "[redacted]")
        assertScrub("gho_abcdefghijklmnopqrstuvwxyz0123456789", "[redacted]")
        assertScrub("github_pat_11ABCDEFG0abcdefghij_klmnopqrstuvwxyz", "[redacted]")
    }
    func testGitLabToken() { assertScrub("glpat-abcdefghij0123456789", "[redacted]") }
    func testSlackToken() { assertScrub("xoxb-123456789012-abcdefghijkl", "[redacted]") }
    func testStripeKeys() {
        assertScrub("sk_live_abcdefghijklmnop", "[redacted]")
        assertScrub("rk_live_abcdefghijklmnop", "[redacted]")
    }
    func testGoogleAPIKey() { assertScrub("AIzaSyA-abcdefghijklmnopqrstuvwxyz01234", "[redacted]") }
    func testNpmToken() { assertScrub("npm_abcdefghijklmnopqrstuvwxyz0123456789", "[redacted]") }
    func testOpenAIAndAnthropicKeys() {
        assertScrub("sk-proj-abcdefghijklmnopqrstuvwxyz012345", "[redacted]")
        assertScrub("sk-ant-api03-abcdefghijklmnopqrstuvwxyz_0123-AA", "[redacted]")
    }
    func testElevenLabsHeader() { assertScrub("xi-api-key: abcdef0123456789", "xi-api-key: [redacted]") }
    func testBearerAuthorization() {
        assertScrub("Authorization: Bearer abc.def-ghi_123", "Authorization: Bearer [redacted]")
    }
    func testJWT() {
        assertScrub("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fw", "[redacted]")
    }
    func testPrivateKeyBlock() {
        assertScrub(
            "a\n-----BEGIN RSA PRIVATE KEY-----\nMIIE\nxyz\n-----END RSA PRIVATE KEY-----\nb",
            "a\n[redacted private key]\nb"
        )
    }
    func testUnterminatedPrivateKeyRedactsToEnd() {
        assertScrub("a\n-----BEGIN OPENSSH PRIVATE KEY-----\nMIIE\nmore", "a\n[redacted private key]")
    }
    func testPasswordAssignments() {
        assertScrub("password=hunter2 next", "password=[redacted] next")
        assertScrub("passwd: s3cret!", "passwd: [redacted]")
        assertScrub("pwd = abc", "pwd = [redacted]")
    }
    func testEnvStyleAssignments() {
        assertScrub("GITHUB_TOKEN=abc123", "GITHUB_TOKEN=[redacted]")
        assertScrub("APP_SECRET=abc123", "APP_SECRET=[redacted]")
        assertScrub("STRIPE_KEY=abc123", "STRIPE_KEY=[redacted]")
        assertScrub("export GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789", "export GITHUB_TOKEN=[redacted]")
    }
    func testJSONAssignment() {
        assertScrub("{\"api_key\": \"abc123\", \"name\": \"x\"}", "{\"api_key\": \"[redacted]\", \"name\": \"x\"}")
        assertScrub("{\"password\":\"p\"}", "{\"password\":\"[redacted]\"}")
    }
    func testURLCredentials() {
        assertScrub("https://user:pass123@github.com/o/r.git", "https://user:[redacted]@github.com/o/r.git")
    }

    // MARK: No false positives

    func testGitStatusUnchanged() {
        let text = """
        On branch feature/voice-agent
        Your branch is ahead of 'origin/feature/voice-agent' by 2 commits.

        Changes not staged for commit:
        \tmodified:   RemuxApp/Sources/Agent/Tools/RemuxToolRouter.swift

        Untracked files:
        \tRemuxAppTests/Agent/AgentSecretRedactorTests.swift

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
        Test Case '-[RemuxTests.RemuxToolRouterTests testApproval]' passed (0.004 seconds).
        CompileSwift normal arm64 /Users/me/Development/remux/RemuxApp/Sources/Agent/Tools/RemuxToolRouter.swift
        SwiftDriver Remux normal arm64 com.apple.xcode.tools.swift.compiler (in target 'Remux' from project 'Remux')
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

    private struct Vector: Decodable {
        let name: String
        let input: String
        let expected: String
    }

    func testSharedVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "redaction-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
        XCTAssertFalse(vectors.isEmpty)
        for vector in vectors {
            XCTAssertEqual(redactor.scrub(vector.input), vector.expected, vector.name)
        }
    }
}
