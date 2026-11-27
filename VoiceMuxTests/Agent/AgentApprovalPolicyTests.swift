import XCTest
@testable import VoiceMux

@MainActor
final class AgentApprovalPolicyTests: XCTestCase {
    private let policy = AgentApprovalPolicy()

    func testDefaultAllowlistIsOnlyLsAndPwd() {
        XCTAssertEqual(policy.allowlistedCommandPrefixes, ["ls", "pwd"])
    }

    func testAllowlistedCommands() {
        for command in ["ls", "  ls -la", "ls -la src", "pwd", "pwd -P"] {
            XCTAssertTrue(policy.isAllowlisted(command), command)
        }
    }

    func testRejectedCommands() {
        for command in [
            "git status; rm -rf ~", "ls `x`", "ls $(x)", "ls a(e:\"x\":)", "ls \u{15}rm", "ls\u{7f}", "ls \u{1b}d",
            "ls !foo", "ls ~", "ls *", "ls ?", "ls [a]", "ls {a,b}", "ls \\x", "ls #x", "ls\tx", "ls é",
            "ls 'x'", "ls \"x\"", "ls ^x", "git status", "git diff", "git log", "cat README.md",
            "xcodebuild test", "lsof", "catalog", "pwdx", "rm -rf x",
        ] {
            XCTAssertFalse(policy.isAllowlisted(command), command)
        }
    }

    func testGitAndCatAreNeverAllowlistedEvenWhenConfigured() {
        var custom = AgentApprovalPolicy()
        custom.allowlistedCommandPrefixes = ["git status", "cat "]
        XCTAssertFalse(custom.isAllowlisted("git status"))
        XCTAssertFalse(custom.isAllowlisted("cat README.md"))
    }

    func testGitAndCatAreRefusedByBasename() {
        var custom = AgentApprovalPolicy()
        custom.allowlistedCommandPrefixes = ["/usr/bin/git status", "/bin/cat", "./git"]
        XCTAssertFalse(custom.isAllowlisted("/usr/bin/git status"))
        XCTAssertFalse(custom.isAllowlisted("/bin/cat x"))
        XCTAssertFalse(custom.isAllowlisted("./git"))
    }

    func testRecognizesShells() {
        for command in ["zsh", "-zsh", "bash", "/bin/bash", "-/usr/local/bin/fish", "sh", "dash", "ksh", "tcsh", "nu", "pwsh"] {
            XCTAssertTrue(AgentApprovalPolicy.isShell(command), command)
        }
        for command in ["vim", "less", "python3", "ssh", "zshx", "", "claude"] {
            XCTAssertFalse(AgentApprovalPolicy.isShell(command), command)
        }
        XCTAssertFalse(AgentApprovalPolicy.isShell(nil))
    }

    func testCustomPrefixWithoutRuleMatchesWordwise() {
        var custom = AgentApprovalPolicy()
        custom.allowlistedCommandPrefixes = ["make test"]
        XCTAssertTrue(custom.isAllowlisted("make test"))
        XCTAssertTrue(custom.isAllowlisted("make test V=1"))
        XCTAssertFalse(custom.isAllowlisted("make testx"))
        XCTAssertFalse(custom.isAllowlisted("make install"))
        XCTAssertFalse(custom.isAllowlisted("git status"))
    }
}

@MainActor
final class AgentApprovalCenterTests: XCTestCase {
    private func request(_ id: String) -> AgentApprovalRequest {
        AgentApprovalRequest(
            id: id, toolName: "type_text", title: "Type text", detail: id, target: nil, scope: nil, isMCP: false,
            call: AgentToolCall(id: id, name: "type_text", arguments: Data(), expectsResponse: true)
        )
    }

    func testDuplicateIdIsRefused() {
        let center = AgentApprovalCenter()
        XCTAssertTrue(center.enqueue(request("a")))
        XCTAssertFalse(center.enqueue(request("a")))
        XCTAssertEqual(center.pending.count, 1)
    }

    func testCancelAllRemovesAndReturnsEveryRequest() {
        let center = AgentApprovalCenter()
        center.enqueue(request("a"))
        center.enqueue(request("b"))
        XCTAssertEqual(center.cancelAll(reason: "ended").map(\.id), ["a", "b"])
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.lastCancellationReason, "ended")
        XCTAssertTrue(center.cancelAll(reason: "again").isEmpty)
    }
}
