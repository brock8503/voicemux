import Foundation
import XCTest

@testable import VoiceMux

/// The upload scanner's less common paths: several passthroughs on one line, a line's carriage return, an upload a
/// new one replaces, the default action, the upload limit, and escapes split across lines.
final class TmuxKittyUploadScannerEdgeTests: XCTestCase {
    private static let esc = "\u{1b}"

    private static func passthrough(_ keys: String, _ data: String = "") -> String {
        let command = "\(esc)_G\(keys)\(data.isEmpty ? "" : ";\(data)")\(esc)\\"
        return "\(esc)Ptmux;" + command.replacingOccurrences(of: esc, with: esc + esc) + "\(esc)\\"
    }

    private static func escaped(_ text: String) -> String {
        String(bytes: TmuxKittyUploadScanner.controlEscaped(Data(text.utf8)), encoding: .utf8) ?? ""
    }

    private static func output(_ pane: Int, _ text: String) -> String {
        "%output %\(pane) \(escaped(text))\n"
    }

    private func scan(_ chunks: [String]) -> [TmuxKittyUploadScanner.Event] {
        var scanner = TmuxKittyUploadScanner()
        return chunks.flatMap { scanner.scan(Data($0.utf8)) }
    }

    private static func upload(
        _ pane: TmuxPaneID, _ id: UInt32, _ passthroughs: [String]
    ) -> TmuxKittyUploadScanner.Event {
        .upload(pane, imageID: id, passthroughs: passthroughs.map { Data($0.utf8) })
    }

    func testEveryUploadOnALineIsKept() {
        let first = Self.passthrough("a=T,U=1,i=1", "AAAA")
        let second = Self.passthrough("a=T,U=1,i=2", "BBBB")
        let chunks = [Self.passthrough("a=T,U=1,i=3,m=1", "CCCC"), Self.passthrough("m=0", "DDDD")]
        XCTAssertEqual(
            scan([Self.output(0, first + " text " + second + chunks[0] + "\r\n" + chunks[1] + " after")]),
            [Self.upload(0, 1, [first]), Self.upload(0, 2, [second]), Self.upload(0, 3, chunks)]
        )
    }

    func testALinesCarriageReturnIsNotPartOfIt() {
        let sent = Self.passthrough("a=T,U=1,i=7", "AAAA")
        XCTAssertEqual(scan(["%output %0 \(Self.escaped(sent))\r\n"]), [Self.upload(0, 7, [sent])])
        let opening = Self.passthrough("a=T,U=1,i=8,m=1", "AAAA")
        let closing = Self.passthrough("m=0", "BBBB")
        let split = opening.index(opening.startIndex, offsetBy: 9)
        XCTAssertEqual(
            scan(["%output %0 \(Self.escaped(String(opening[..<split])))\r\n",
                  "%output %0 \(Self.escaped(String(opening[split...]) + closing))\r\n"]),
            [Self.upload(0, 8, [opening, closing])]
        )
    }

    func testANewUploadReplacesTheOneUnderWay() {
        let replaced = Self.passthrough("a=T,U=1,i=1,m=1", "AAAA")
        let whole = Self.passthrough("a=T,U=1,i=2", "BBBB")
        let stray = Self.passthrough("m=0", "CCCC")
        XCTAssertEqual(scan([Self.output(0, replaced), Self.output(0, whole), Self.output(0, stray)]),
                       [Self.upload(0, 2, [whole])], "the replaced upload's last chunk keeps nothing")
        let restarted = [Self.passthrough("a=t,i=3,m=1", "DDDD"), Self.passthrough("m=0", "EEEE")]
        XCTAssertEqual(scan([Self.output(0, replaced)] + restarted.map { Self.output(0, $0) }),
                       [Self.upload(0, 3, restarted)])
    }

    func testAChunkWithoutMoreToComeEndsTheUpload() {
        let chunks = [Self.passthrough("a=T,U=1,i=4,m=1", "AAAA"), Self.passthrough("q=2", "BBBB")]
        XCTAssertEqual(scan(chunks.map { Self.output(0, $0) }), [Self.upload(0, 4, chunks)])
    }

    func testWithNoActionAnUploadIsATransmit() {
        let sent = Self.passthrough("i=6,f=100", "AAAA")
        XCTAssertEqual(scan([Self.output(0, sent)]), [Self.upload(0, 6, [sent])])
        XCTAssertEqual(scan([Self.output(0, Self.passthrough("i=x,f=100", "AAAA"))]), [], "no usable id")
    }

    func testAnUploadPastTheLimitIsDroppedAndTheNextKept() {
        let part = String(repeating: "A", count: TmuxKittyUploadScanner.uploadLimit / 3 + 1024)
        let chunks = [Self.passthrough("a=T,U=1,i=1,m=1", part)]
            + Array(repeating: Self.passthrough("m=1", part), count: 2) + [Self.passthrough("m=0", "BBBB")]
        let next = Self.passthrough("a=T,U=1,i=2", "CCCC")
        XCTAssertEqual(scan(chunks.map { Self.output(0, $0) } + [Self.output(0, next)]), [Self.upload(0, 2, [next])])
    }

    func testAnEscapeALineEndsInsideIsReadWithTheNextLine() throws {
        let chunks = [Self.passthrough("a=T,U=1,i=9,m=1", "AAAA"), Self.passthrough("m=0", "BBBB")]
        let text = Self.escaped(chunks.joined())
        let doubled = try XCTUnwrap(text.range(of: #"\033\033"#))
        for cut in 1...3 {
            let split = text.index(doubled.lowerBound, offsetBy: cut)
            XCTAssertEqual(
                scan(["%output %0 \(text[..<split])\n", "%output %0 \(text[split...])\n"]),
                [Self.upload(0, 9, chunks)], "cut \(cut) bytes into an escape"
            )
        }
    }

    func testAnEscapeThatIsNotOctalIsSkipped() {
        let sent = Self.passthrough("a=T,U=1,i=5", "AAAA")
        let text = Self.escaped(sent).replacingOccurrences(of: ";AAAA", with: #";AA\9xyAA"#)
        XCTAssertEqual(scan(["%output %0 \(text)\n"]), [Self.upload(0, 5, [sent])])
    }
}
