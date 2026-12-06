import Foundation
import XCTest

@testable import VoiceMux

/// A program in tmux (kitty-img) sends each kitty command wrapped for passthrough, which tmux writes octal-escaped on
/// the pane's `%output` line; the scanner keeps the uploads a relaunched app can feed again, whole, however the
/// transport's chunks and tmux's lines split them.
final class TmuxKittyUploadScannerTests: XCTestCase {
    private static let esc = "\u{1b}"

    /// A kitty command (`ESC _ G <keys> ; <data> ESC \`) wrapped for tmux's passthrough, ESC doubled inside.
    private static func passthrough(_ keys: String, _ data: String = "") -> String {
        let command = "\(esc)_G\(keys)\(data.isEmpty ? "" : ";\(data)")\(esc)\\"
        return "\(esc)Ptmux;" + command.replacingOccurrences(of: esc, with: esc + esc) + "\(esc)\\"
    }

    /// `text` as tmux escapes it in `%output`.
    private static func escaped(_ text: String) -> String {
        String(decoding: TmuxKittyUploadScanner.controlEscaped(Data(text.utf8)), as: UTF8.self)
    }

    private static func output(_ pane: Int, _ text: String) -> String {
        "%output %\(pane) \(escaped(text))\n"
    }

    private func scan(_ chunks: [String]) -> [TmuxKittyUploadScanner.Event] {
        var scanner = TmuxKittyUploadScanner()
        return chunks.flatMap { scanner.scan(Data($0.utf8)) }
    }

    private static func upload(_ pane: TmuxPaneID, _ id: UInt32, _ passthroughs: [String]) -> TmuxKittyUploadScanner.Event {
        .upload(pane, imageID: id, passthroughs: passthroughs.map { Data($0.utf8) })
    }

    func testAPlaceholderUploadIsKeptAsSent() {
        let sent = Self.passthrough("a=T,U=1,i=7,q=2,f=24,s=1,v=1", "AAAA")
        XCTAssertEqual(scan([Self.output(3, "before " + sent + " after")]), [Self.upload(3, 7, [sent])])
        let transmitOnly = Self.passthrough("a=t,i=9,f=100", "iVBO")
        XCTAssertEqual(scan([Self.output(0, transmitOnly)]), [Self.upload(0, 9, [transmitOnly])])
        XCTAssertEqual(scan(["%extended-output %4 12 : \(Self.escaped(sent))\n"]), [Self.upload(4, 7, [sent])])
    }

    func testAChunkedUploadIsKeptWholeOnceItsLastChunkComes() {
        let chunks = [
            Self.passthrough("a=T,U=1,i=12,f=100,m=1", "AAAA"),
            Self.passthrough("m=1", "BBBB"),
            Self.passthrough("m=0", "CCCC"),
        ]
        XCTAssertEqual(scan([Self.output(2, chunks[0]), Self.output(2, chunks[1])]), [])
        XCTAssertEqual(scan(chunks.map { Self.output(2, $0) }), [Self.upload(2, 12, chunks)])
    }

    /// tmux drops a paused pane's output until the client recaptures it: an upload the pause cut is kept as nothing,
    /// in one chunk or across several, and an upload begun after the pause is kept whole. Another pane's pause cuts
    /// nothing of this one's.
    func testAPauseCutsTheUploadUnderWay() {
        let opening = Self.passthrough("a=T,U=1,i=12,f=100,m=1", "AAAA")
        let closing = Self.passthrough("m=0", "CCCC")
        XCTAssertEqual(scan([Self.output(2, opening) + "%pause %2\n" + Self.output(2, closing)]), [])
        XCTAssertEqual(scan([Self.output(2, opening), "%pause %2\n", Self.output(2, closing)]), [])
        XCTAssertEqual(
            scan([Self.output(2, opening) + "%pause %3\n" + Self.output(2, closing)]),
            [Self.upload(2, 12, [opening, closing])]
        )
        let whole = Self.passthrough("a=T,U=1,i=13,f=100", "DDDD")
        XCTAssertEqual(
            scan([Self.output(2, opening) + "%pause %2\n" + Self.output(2, whole)]),
            [Self.upload(2, 13, [whole])]
        )
    }

    func testSplitsAnywhereFindTheSameUpload() {
        let chunks = [Self.passthrough("a=T,U=1,i=5,m=1", "QUJD"), Self.passthrough("m=0", "REVG")]
        // tmux's lines split the passthrough mid-escape, and the transport's chunks split those lines anywhere.
        let text = Self.escaped("x" + chunks.joined() + "y")
        let expected = [Self.upload(1, 5, chunks)]
        for lineSplit in stride(from: 1, to: text.utf8.count, by: 3) {
            let bytes = Array(text.utf8)
            let lines = "%output %1 " + String(decoding: bytes[..<lineSplit], as: UTF8.self) + "\n"
                + "%output %1 " + String(decoding: bytes[lineSplit...], as: UTF8.self) + "\n"
            XCTAssertEqual(scan([lines]), expected, "lines split at \(lineSplit)")
            let all = Array(lines.utf8)
            for chunkSplit in stride(from: 1, to: all.count, by: 7) {
                XCTAssertEqual(
                    scan([String(decoding: all[..<chunkSplit], as: UTF8.self),
                          String(decoding: all[chunkSplit...], as: UTF8.self)]),
                    expected, "lines split at \(lineSplit), chunks at \(chunkSplit)"
                )
            }
        }
    }

    func testPanesKeepTheirOwnUploads() {
        let first = [Self.passthrough("a=T,U=1,i=1,m=1", "AAAA"), Self.passthrough("m=0", "BBBB")]
        let second = Self.passthrough("a=T,U=1,i=2", "CCCC")
        XCTAssertEqual(
            scan([Self.output(1, first[0]), Self.output(2, second), Self.output(1, first[1])]),
            [Self.upload(2, 2, [second]), Self.upload(1, 1, first)]
        )
    }

    func testUploadsThatCouldDrawOrReadFilesArentKept() {
        XCTAssertEqual(scan([
            Self.output(0, Self.passthrough("a=T,i=3,f=100", "AAAA")),
            Self.output(0, Self.passthrough("a=T,U=1,i=4,t=f", "L3RtcC9h")),
            Self.output(0, Self.passthrough("a=T,U=1,I=5", "AAAA")),
            Self.output(0, Self.passthrough("a=T,U=1", "AAAA")),
            Self.output(0, Self.passthrough("a=q,i=31,s=1,v=1", "AAAA")),
            Self.output(0, Self.passthrough("a=p,U=1,i=6")),
        ]), [], "a placement at the cursor, a file, an image number, no id, a query, a put")
        // A chunked one that isn't kept is still followed to its end, so its chunks aren't taken for another's.
        let kept = Self.passthrough("a=T,U=1,i=8", "AAAA")
        XCTAssertEqual(scan([
            Self.output(0, Self.passthrough("a=T,i=3,m=1", "AAAA")),
            Self.output(0, Self.passthrough("m=0", "BBBB")),
            Self.output(0, kept),
        ]), [Self.upload(0, 8, [kept])])
    }

    /// Only an upper case delete frees a picture: a lower case one, the default `d=a` included, takes its placements
    /// away and keeps it for the program to place again.
    func testDeletesThatFreeThePictureArePassedOn() {
        XCTAssertEqual(scan([
            Self.output(0, Self.passthrough("a=d,d=i,i=7")),
            Self.output(0, Self.passthrough("a=d,d=I,i=8")),
            Self.output(0, Self.passthrough("a=d,d=a")),
            Self.output(0, Self.passthrough("a=d")),
            Self.output(0, Self.passthrough("a=d,d=A")),
            Self.output(0, Self.passthrough("a=d,d=c")),
            Self.output(0, Self.passthrough("a=d,d=I")),
        ]), [.deleted(0, imageID: 8), .deletedAll(0)])
    }

    func testTextAndOtherSequencesArentUploads() {
        XCTAssertEqual(scan([
            Self.output(0, "Ptmux; \(Self.esc)[31mred\(Self.esc)[0m \\033Ptmux; typed"),
            Self.output(0, "\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)]52;c;aGk=\(Self.esc)\(Self.esc)\\\(Self.esc)\\"),
            "%begin 1 1 0\n\(Self.escaped(Self.passthrough("a=T,U=1,i=1", "AAAA")))\n%end 1 1 0\n",
        ]), [], "plain text, a typed backslash, another passthrough, a reply")
    }

    func testAForgottenPaneDropsTheUploadUnderWay() {
        var scanner = TmuxKittyUploadScanner()
        _ = scanner.scan(Data(Self.output(1, Self.passthrough("a=T,U=1,i=1,m=1", "AAAA")).utf8))
        scanner.forget(1)
        XCTAssertEqual(scanner.scan(Data(Self.output(1, Self.passthrough("m=0", "BBBB")).utf8)), [])
    }

    func testControlEscapingIsTmuxs() {
        let bytes = Data([0x1B, 0x5C, 0x00, 0x1F, 0x20, 0x41, 0x7F, 0xC3])
        XCTAssertEqual(
            TmuxKittyUploadScanner.controlEscaped(bytes),
            Data(#"\033\134\000\037 A"#.utf8) + Data([0x7F, 0xC3])
        )
    }

    /// A pane is mid-upload from its passthrough's ESC to the last chunk's end: inside one, between chunks, and on a
    /// line ending in the start's first bytes.
    func testAPaneIsMidUploadFromAPassthroughsStartToItsLastChunk() {
        var scanner = TmuxKittyUploadScanner()
        let pane = TmuxPaneID(rawValue: 2)
        let first = Self.passthrough("a=T,U=1,i=5,q=2,m=1", "AAAA")
        let last = Self.passthrough("m=0", "BBBB")
        XCTAssertFalse(scanner.isMidUpload(pane))
        _ = scanner.scan(Data(Self.output(2, "text \(Self.esc)[31mred").utf8))
        XCTAssertFalse(scanner.isMidUpload(pane), "plain output")
        _ = scanner.scan(Data(Self.output(2, String(first.prefix(20))).utf8))
        XCTAssertTrue(scanner.isMidUpload(pane), "inside a passthrough")
        _ = scanner.scan(Data(Self.output(2, String(first.dropFirst(20))).utf8))
        XCTAssertTrue(scanner.isMidUpload(pane), "between chunks")
        XCTAssertFalse(scanner.isMidUpload(TmuxPaneID(rawValue: 3)), "another pane")
        _ = scanner.scan(Data(Self.output(2, "\(Self.esc)P").utf8))
        XCTAssertTrue(scanner.isMidUpload(pane), "a passthrough's start begun")
        XCTAssertEqual(scanner.scan(Data(Self.output(2, String(last.dropFirst(2))).utf8)),
                       [Self.upload(2, 5, [first, last])])
        XCTAssertFalse(scanner.isMidUpload(pane), "the upload through")
    }
}
