import XCTest
@testable import Remux

@MainActor
final class AgentApprovalPolicyTests: XCTestCase {
    private let policy = AgentApprovalPolicy()

    func testDefaultAllowlistHasNoBuildCommands() {
        XCTAssertEqual(policy.allowlistedCommandPrefixes, ["git status", "git diff", "git log", "ls", "pwd", "cat "])
    }

    func testAllowlistedCommands() {
        for command in [
            "git status", "  git status --short", "git diff", "git diff --stat", "git log --oneline -5",
            "git log --no-ext-diff", "ls", "ls -la src", "pwd", "pwd -P", "cat README.md", "cat a.txt b.txt",
        ] {
            XCTAssertTrue(policy.isAllowlisted(command), command)
        }
    }

    func testRejectedCommands() {
        for command in [
            "git status; rm -rf ~", "ls `x`", "ls $(x)", "ls a(e:\"x\":)", "ls \u{15}rm", "ls\u{7f}", "ls \u{1b}d",
            "ls !foo", "ls ~", "ls *", "ls ?", "ls [a]", "ls {a,b}", "ls \\x", "ls #x", "ls\tx", "ls é",
            "cat 'x'", "cat \"x\"", "cat .s''sh/id_rsa", "ls ^x",
            "git log --output=/tmp/x", "git log --outp=/tmp/x", "git diff --ext-diff", "git diff --ext",
            "git diff --textconv", "git diff --textc", "git log --exec=x", "git -c a=b status",
            "git status -c x", "git log -C", "git -C /tmp status", "git -p log", "git log -p",
            "git --paginate log", "git log --pag", "git push", "git", "git stash",
            "cat", "cat .ssh/config", "cat ~/.aws/credentials", "cat .gnupg/x", "cat .netrc", "cat .env.local",
            "cat id_ed25519", "cat my-credentials.json", "cat SECRET.txt", "cat token", "cat a.pem", "cat a.KEY",
            "xcodebuild test", "lsof", "catalog", "pwdx", "rm -rf x",
        ] {
            XCTAssertFalse(policy.isAllowlisted(command), command)
        }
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
            id: id, toolName: "type_text", title: "Type text", detail: id, target: nil, isMCP: false,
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
