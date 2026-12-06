import Foundation
import XCTest

@testable import VoiceMux

/// Another program's frame landing inside a kitty upload's passthrough (Claude Code drawing while `kitty-img`
/// uploads) is taken out, so the upload stays whole, and fed after it.
final class TmuxPassthroughFilterTests: XCTestCase {
    private static let esc = "\u{1b}"
    /// A kitty chunk, wrapped as `kitty-img` wraps it: `payloadA` then `payloadB` as its data.
    private static func chunk(_ payloadA: String, _ payloadB: String, inserting frame: String = "") -> String {
        "\(esc)Ptmux;\(esc)\(esc)_Ga=T,U=1,i=7,q=2,f=100,m=1;\(payloadA)\(frame)\(payloadB)\(esc)\(esc)\\\(esc)\\"
    }
    private static let a = String(repeating: "QUJD", count: 40)
    private static let b = String(repeating: "REVG", count: 40)
    /// Claude Code's frame: synchronized, erasing lines, a title and a link each ended by `ESC \`, and text.
    private static let claudeFrame = "\(esc)[?2026h\(esc)[2K\(esc)[1A\(esc)]0;* Claude\(esc)\\"
        + "\(esc)]8;;https://example.com/docs\(esc)\\docs\(esc)]8;;\(esc)\\ * thinking 12\r\n\(esc)[?2026l"

    func testALineWithNoPassthroughGoesOnAsItCame() {
        var filter = TmuxPassthroughFilter()
        let line = "%output %0 hello \\033[31mred\\033[0m \\134 done\\015\\012\n"
        XCTAssertEqual(filter.filter(Data(line.utf8)), Data(line.utf8))
        XCTAssertEqual(filter.filter(Data("%begin 1 1 0\nanything \\033Ptmux;\n%end 1 1 0\n".utf8)),
                       Data("%begin 1 1 0\nanything \\033Ptmux;\n%end 1 1 0\n".utf8))
    }

    func testAWholeUploadGoesOnAsItCame() {
        var filter = TmuxPassthroughFilter()
        let line = output(0, Self.chunk(Self.a, Self.b))
        XCTAssertEqual(filter.filter(line), line)
        XCTAssertEqual(filter.takeCuts(), [:])
    }

    /// The title's and the link's `ESC \` no longer end the passthrough, which put the rest of the chunk on screen as
    /// text: the chunk goes on whole and the frame comes after it.
    func testAFrameWithATitleAndALinkIsTakenOutAndFedAfterTheUpload() {
        var filter = TmuxPassthroughFilter()
        let fed = filter.filter(output(0, "before " + Self.chunk(Self.a, Self.b, inserting: Self.claudeFrame) + " after"))
        XCTAssertEqual(stream(of: 0, in: fed), "before " + Self.chunk(Self.a, Self.b) + Self.claudeFrame + " after")
        XCTAssertEqual(filter.takeCuts()[TmuxPaneID(rawValue: 0)]?.sequences, 7)
    }

    func testACSIAloneIsTakenOut() {
        var filter = TmuxPassthroughFilter()
        let frame = "\(Self.esc)[?2026h\(Self.esc)[2K\(Self.esc)[1A\(Self.esc)[?2026l"
        let fed = filter.filter(output(3, Self.chunk(Self.a, Self.b, inserting: frame)))
        XCTAssertEqual(stream(of: 3, in: fed), Self.chunk(Self.a, Self.b) + frame)
    }

    /// The program's text after its last sequence runs up to the payload again: through the last byte no payload has.
    func testTheProgramsTextBeforeThePayloadGoesOnIsTakenOut() {
        var filter = TmuxPassthroughFilter()
        let frame = "\(Self.esc)[2K\(Self.esc)[G* thinking 12\r\n"
        let fed = filter.filter(output(0, Self.chunk(Self.a, Self.b, inserting: frame)))
        XCTAssertEqual(stream(of: 0, in: fed), Self.chunk(Self.a, Self.b) + frame)
    }

    /// tmux splits a pane's output into lines where it likes, and the transport into chunks: the upload, the frame
    /// and even one sequence go on over them.
    func testAnUploadAndAFrameSplitOverLinesAndChunks() {
        let whole = Self.chunk(Self.a, Self.b, inserting: Self.claudeFrame) + "$ "
        let expected = Self.chunk(Self.a, Self.b) + Self.claudeFrame + "$ "
        for lineCut in stride(from: 5, to: whole.utf8.count, by: 7) {
            var filter = TmuxPassthroughFilter()
            let bytes = Array(whole.utf8)
            let lines = output(0, String(decoding: bytes[..<lineCut], as: UTF8.self))
                + Data("%output %1 other pane\n".utf8)
                + output(0, String(decoding: bytes[lineCut...], as: UTF8.self))
            var fed = Data()
            for chunkStart in stride(from: 0, to: lines.count, by: 61) {
                fed.append(filter.filter(lines.subdata(in: chunkStart..<min(chunkStart + 61, lines.count))))
            }
            XCTAssertEqual(stream(of: 0, in: fed), expected, "line cut at \(lineCut)")
            XCTAssertEqual(stream(of: 1, in: fed), "other pane")
        }
    }

    func testEachPaneHasItsOwnPassthrough() {
        var filter = TmuxPassthroughFilter()
        let open = "\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)_Ga=T,i=7;\(Self.a)"
        var fed = filter.filter(output(0, open))
        // Pane 1's own sequences are its output, not another program's in pane 0's upload.
        fed.append(filter.filter(output(1, "\(Self.esc)[31mred\(Self.esc)]0;title\(Self.esc)\\")))
        fed.append(filter.filter(output(0, "\(Self.b)\(Self.esc)\(Self.esc)\\\(Self.esc)\\")))
        XCTAssertEqual(stream(of: 1, in: fed), "\(Self.esc)[31mred\(Self.esc)]0;title\(Self.esc)\\")
        XCTAssertEqual(stream(of: 0, in: fed), open + Self.b + "\(Self.esc)\(Self.esc)\\\(Self.esc)\\")
    }

    func testExtendedOutputIsFilteredToo() {
        var filter = TmuxPassthroughFilter()
        let payload = Self.escaped(Self.chunk(Self.a, Self.b, inserting: Self.claudeFrame))
        let fed = filter.filter(Data("%extended-output %2 120 : \(payload)\n".utf8))
        let text = String(decoding: fed, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("%extended-output %2 120 : "))
        XCTAssertTrue(text.contains(Self.escaped(Self.chunk(Self.a, Self.b))), text)
    }

    /// A pane tmux paused starts again from its capture, outside any passthrough.
    func testAForgottenPaneStartsOutsideAPassthrough() {
        var filter = TmuxPassthroughFilter()
        _ = filter.filter(output(0, "\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)_Ga=T;\(Self.a)"))
        filter.forget(TmuxPaneID(rawValue: 0))
        let line = output(0, "\(Self.esc)[31mred")
        XCTAssertEqual(filter.filter(line), line)
    }

    // MARK: Helpers

    private func output(_ pane: UInt64, _ text: String) -> Data {
        Data("%output %\(pane) \(Self.escaped(text))\n".utf8)
    }

    private static func escaped(_ text: String) -> String {
        String(decoding: TmuxKittyUploadScanner.controlEscaped(Data(text.utf8)), as: UTF8.self)
    }

    /// The bytes fed for `pane`: its lines' payloads, unescaped, in order.
    private func stream(of pane: UInt64, in fed: Data) -> String {
        let header = "%output %\(pane) "
        var bytes: [UInt8] = []
        for line in String(decoding: fed, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        where line.hasPrefix(header) {
            let payload = Array(line.dropFirst(header.count).utf8)
            var index = 0
            while index < payload.count {
                if payload[index] == UInt8(ascii: "\\"), index + 3 < payload.count,
                   let value = UInt8(String(decoding: payload[(index + 1)...(index + 3)], as: UTF8.self), radix: 8) {
                    bytes.append(value)
                    index += 4
                } else {
                    bytes.append(payload[index])
                    index += 1
                }
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
