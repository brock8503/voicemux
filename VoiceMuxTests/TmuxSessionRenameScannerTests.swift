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
        XCTAssertEqual(names, [nil, "renamed"])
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
