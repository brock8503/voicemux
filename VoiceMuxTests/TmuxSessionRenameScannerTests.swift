import XCTest
@testable import VoiceMux

/// tmux tells every control client of a session's rename (`%session-renamed $N name`), by anyone; the scanner gives
/// the new name only for the session this client is attached to, which `%session-changed $N name` names.
final class TmuxSessionRenameScannerTests: XCTestCase {
    private func scan(_ chunks: [String], scanner: inout TmuxSessionRenameScanner) -> [String?] {
        chunks.map { scanner.scan(Data($0.utf8)) }
    }

    func testTheAttachedSessionsRenameGivesItsNewName() {
        var scanner = TmuxSessionRenameScanner()
        let names = scan(["%session-changed $42 main\n", "%session-renamed $42 work notes\n"], scanner: &scanner)
        XCTAssertEqual(names, [nil, "work notes"])
    }

    func testAnotherSessionsRenameGivesNothing() {
        var scanner = TmuxSessionRenameScanner()
        let names = scan(["%session-changed $42 main\n%session-renamed $7 other\n"], scanner: &scanner)
        XCTAssertEqual(names, [nil])
    }

    func testARenameBeforeTheAttachIsKnownGivesNothing() {
        var scanner = TmuxSessionRenameScanner()
        XCTAssertNil(scanner.scan(Data("%session-renamed $42 work\n".utf8)))
    }

    func testASwitchFollowsTheNewSession() {
        var scanner = TmuxSessionRenameScanner()
        let names = scan([
            "%session-changed $42 main\n%session-changed $7 other\n",
            "%session-renamed $42 old\n%session-renamed $7 renamed\n"
        ], scanner: &scanner)
        XCTAssertEqual(names, ["other", "renamed"])
    }

    /// tmux moves the client to another session, as `detach-on-destroy off` does when its session is killed: the
    /// scanner gives the new session's name and says it was a switch.
    func testASwitchTmuxMakesGivesTheNewSessionsName() {
        var scanner = TmuxSessionRenameScanner()
        XCTAssertNil(scanner.scan(Data("%session-changed $42 main\n".utf8)))
        XCTAssertFalse(scanner.didSwitch, "the attach is not a switch")
        XCTAssertEqual(scanner.scan(Data("%session-changed $7 other side\r\n".utf8)), "other side")
        XCTAssertTrue(scanner.didSwitch)
        XCTAssertEqual(scanner.scan(Data("%session-renamed $7 later\n".utf8)), "later")
        XCTAssertFalse(scanner.didSwitch, "a rename is not a switch")
    }

    func testTheSameSessionAgainIsNoSwitch() {
        var scanner = TmuxSessionRenameScanner()
        let names = scan(["%session-changed $42 main\n", "%session-changed $42 main\n"], scanner: &scanner)
        XCTAssertEqual(names, [nil, nil])
        XCTAssertFalse(scanner.didSwitch)
    }

    func testALineSplitAcrossChunksIsReadWhenItEnds() {
        var scanner = TmuxSessionRenameScanner()
        let chunks = ["%session-chan", "ged $42 main\n%session-ren", "amed $42 dé", "ploy-漢字\r\n"]
        let names = scan(chunks, scanner: &scanner)
        XCTAssertEqual(names, [nil, nil, nil, "déploy-漢字"])
    }

    func testTheLastRenameInAChunkWins() {
        var scanner = TmuxSessionRenameScanner()
        let chunk = "%session-changed $42 main\n%session-renamed $42 a\n%output %0 x\n%session-renamed $42 b\n"
        XCTAssertEqual(scanner.scan(Data(chunk.utf8)), "b")
    }

    func testANameLongerThanTheLimitIsNeverCut() {
        var scanner = TmuxSessionRenameScanner()
        _ = scanner.scan(Data("%session-changed $42 main\n".utf8))
        let long = String(repeating: "n", count: TmuxSessionRenameScanner.lineLimit)
        XCTAssertNil(scanner.scan(Data("%session-renamed $42 \(long)\n".utf8)))
        XCTAssertEqual(scanner.scan(Data("%session-renamed $42 short\n".utf8)), "short")
    }

    func testOutputThatLooksLikeANotificationIsNot() {
        var scanner = TmuxSessionRenameScanner()
        let chunk = "%session-changed $42 main\n%output %0 %session-renamed $42 fake\n"
        XCTAssertNil(scanner.scan(Data(chunk.utf8)))
    }
}
