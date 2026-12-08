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
        XCTAssertLessThan(cpuTime { _ = redactor.scrub(text) }, .milliseconds(50))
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
        for (name, input) in inputs {
            XCTAssertLessThan(cpuTime { _ = redactor.scrub(input) }, .milliseconds(50), name)
        }
    }

    /// The least CPU time this thread spends on `work` in `runs` tries: what the work costs, without the time a
    /// loaded machine spends on other threads, which a wall clock counts (a full suite on a busy Mac took 69 ms of
    /// wall time for a 30 ms scrub). A scrub that backtracks still burns its time here, so it still fails.
    private func cpuTime(runs: Int = 3, _ work: () -> Void) -> Duration {
        var best = Duration.seconds(60)
        for _ in 0..<runs {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            work()
            let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            best = min(best, .nanoseconds(Int64(end - start)))
        }
        return best
    }

    /// Text that keeps one rule trying and failing, by the rule, made `count` units long. Shared with
    /// tools/voicemux-mcp/test/redaction.test.ts.
    static let ruleProbes: [(rule: String, unit: String, tail: String?)] = [
        ("url credentials", "://a:", nil),
        ("authorization header", "Authorization: ", nil),
        ("cookie header", "cookie:", nil),
        ("xi-api-key", "xi-api-key:", nil),
        ("AWS key", "AKIA", nil),
        ("GitHub token", "ghp_", nil),
        ("GitHub fine-grained token", "github_pat_", nil),
        ("GitLab token", "glpat-", nil),
        ("Slack token", "xoxb-", nil),
        ("Stripe key", "sk_live_", nil),
        ("Google API key", "AIza-", nil),
        ("npm token", "npm_", nil),
        ("sk- key", "sk-", nil),
        ("JWT", "eyJ-", nil),
        ("private key block", "-----BEGIN ", nil),
        ("private key end line", "-----END RSA PRIVATE KE", nil),
        ("JSON assignment", "\"a\": \"", nil),
        ("JSON name before a run of spaces", "\"a\"", " "),
        ("assignment", "a =", nil),
        ("assignment name before a run of spaces", "a", " "),
    ]

    static func probe(_ unit: String, tail: String?, length: Int) -> String {
        if let tail { return unit + String(repeating: tail, count: length) }
        return String(repeating: unit, count: (length + unit.count - 1) / unit.count)
    }

    /// Each rule takes time in line with its input's length: four times the text in under eight times the
    /// time, where a rule that tries again from every start would take sixteen. The two lengths are timed in
    /// turn, five rounds, and each keeps its best CPU time: a wall clock let a loaded full run, which preempts a 5 ms
    /// scrub far more often than a 2 ms one, time the JWT rule's 16K at eleven times its 4K. A best time can't come in
    /// under what the rule really costs, so a slow rule still fails. A floor of a millisecond keeps timer noise on a
    /// quick scrub from failing it.
    func testEachRuleScrubsInLinearTime() {
        for probe in Self.ruleProbes {
            let short = Self.probe(probe.unit, tail: probe.tail, length: 4096)
            let long = Self.probe(probe.unit, tail: probe.tail, length: 16384)
            _ = redactor.scrub(short)
            _ = redactor.scrub(long)
            var once = Duration.seconds(60)
            var fourTimes = Duration.seconds(60)
            for _ in 0..<5 {
                once = min(once, cpuTime(runs: 1) { _ = redactor.scrub(short) })
                fourTimes = min(fourTimes, cpuTime(runs: 1) { _ = redactor.scrub(long) })
            }
            XCTAssertLessThan(fourTimes, once * 8 + .milliseconds(1), "\(probe.rule): \(once) for 4K, \(fourTimes) for 16K")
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
