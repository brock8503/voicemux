import Foundation
import XCTest

@testable import VoiceMux

/// Each kind of sequence another program can write inside a kitty upload's passthrough, and the limits the filter
/// holds to, each taken out and fed after the upload as `TmuxPassthroughFilter` describes.
final class TmuxPassthroughFilterSequenceTests: XCTestCase {
    private static let esc = "\u{1b}"
    private static let payloadA = String(repeating: "QUJD", count: 40)
    private static let payloadB = String(repeating: "REVG", count: 40)
    private static let pane = TmuxPaneID(rawValue: 0)

    private static func chunk(_ payloadA: String, _ payloadB: String, inserting frame: String = "") -> String {
        "\(esc)Ptmux;\(esc)\(esc)_Ga=T,U=1,i=7,q=2,f=100,m=1;\(payloadA)\(frame)\(payloadB)\(esc)\(esc)\\\(esc)\\"
    }

    func testAnOSCEndedByBELIsTakenOut() {
        assertTakenOut("\(Self.esc)]0;title\u{07}", sequences: 1)
    }

    func testStringSequencesAreTakenOutToTheirEnd() {
        for introducer in ["P", "_", "^", "X"] {
            assertTakenOut("\(Self.esc)\(introducer)some;text\(Self.esc)\\", sequences: 1)
        }
    }

    func testTwoByteEscapesAreTakenOut() {
        assertTakenOut("\(Self.esc)7\(Self.esc)(B\(Self.esc)8", sequences: 3)
    }

    /// An ESC before a control byte is a sequence of its own; the control byte, no payload's, goes with it.
    func testAnESCBeforeAControlByteIsTakenOutWithIt() {
        assertTakenOut("\(Self.esc)\r", sequences: 1)
    }

    /// An ESC inside an OSC that doesn't end it leaves the OSC going on.
    func testAnESCInsideAnOSCThatIsNotItsEndKeepsReadingIt() {
        assertTakenOut("\(Self.esc)]0;a\(Self.esc)\(Self.esc)b\(Self.esc)\\", sequences: 1)
    }

    /// Payload bytes long after a sequence go on as payload; the program's text before them is taken out.
    func testAFarNextSequenceLeavesThePayloadBetween() {
        let between = String(repeating: "Z", count: 600)
        var filter = TmuxPassthroughFilter()
        let fed = filter.filter(output("\(Self.esc)[1Ax!\(between)\(Self.esc)[2K", around: Self.payloadB))
        let expected = Self.chunk(Self.payloadA, between + Self.payloadB) + "\(Self.esc)[1Ax!\(Self.esc)[2K"
        XCTAssertEqual(stream(fed), expected)
        XCTAssertEqual(filter.takeCuts()[Self.pane], .init(sequences: 2, bytes: 4 + 2 + 4))
    }

    /// Past `gapLimit` bytes after a sequence, the payload goes on without waiting for the next ESC.
    func testALongPayloadAfterASequenceIsDecidedAtTheGapLimit() {
        let longB = String(repeating: "REVG", count: 1_500)
        var filter = TmuxPassthroughFilter()
        let fed = filter.filter(output("\(Self.esc)[2Khi ", around: longB))
        XCTAssertEqual(stream(fed), Self.chunk(Self.payloadA, longB) + "\(Self.esc)[2Khi ")
        XCTAssertEqual(filter.takeCuts()[Self.pane], .init(sequences: 1, bytes: 4 + 3))
    }

    /// A sequence longer than `sequenceLimit` ends there; what follows it is payload-like and goes on.
    func testASequencePastTheLimitIsTakenAsEnded() {
        let body = String(repeating: "x", count: 5_000)
        var filter = TmuxPassthroughFilter()
        let fed = filter.filter(output("\(Self.esc)]0;\(body)", around: Self.payloadB))
        let taken = 4 + TmuxPassthroughFilter.sequenceLimit - 4
        let kept = String(repeating: "x", count: 5_000 - (taken - 4))
        let expected = Self.chunk(Self.payloadA, kept + Self.payloadB) + "\(Self.esc)]0;" + body.prefix(taken - 4)
        XCTAssertEqual(stream(fed), expected)
        XCTAssertEqual(filter.takeCuts()[Self.pane], .init(sequences: 1, bytes: taken))
    }

    /// What a line leaves held past `heldLimit` is dropped and counted.
    func testHeldBytesPastTheLimitAreDropped() {
        let sequence = "\(Self.esc)[" + String(repeating: "1", count: 4_000) + "m"
        let frame = String(repeating: sequence, count: 270)
        let open = "\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)_Ga=T,i=7;\(Self.payloadA)"
        var filter = TmuxPassthroughFilter()
        var fed = filter.filter(Self.line(open + frame))
        fed.append(filter.filter(Self.line("\(Self.payloadB)\(Self.esc)\(Self.esc)\\\(Self.esc)\\")))
        let kept = String(frame.utf8.prefix(TmuxPassthroughFilter.heldLimit)) ?? ""
        XCTAssertEqual(stream(fed), open + Self.payloadB + "\(Self.esc)\(Self.esc)\\\(Self.esc)\\" + kept)
        // The dropped bytes count twice: once taken out, once dropped.
        let dropped = frame.utf8.count - TmuxPassthroughFilter.heldLimit
        XCTAssertEqual(filter.takeCuts()[Self.pane], .init(sequences: 270, bytes: frame.utf8.count + dropped))
    }

    /// `ESC P` that isn't `Ptmux;` is no passthrough; an ESC partway through restarts the match.
    func testOnlyAWholePrefixStartsAPassthrough() {
        var filter = TmuxPassthroughFilter()
        let plain = Self.line("\(Self.esc)Ptmx;\(Self.esc)[31mred")
        XCTAssertEqual(filter.filter(plain), plain)
        let restarted = "\(Self.esc)Ptm\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)_Ga=T;\(Self.payloadA)\(Self.esc)[2K"
            + "\(Self.payloadB)\(Self.esc)\(Self.esc)\\\(Self.esc)\\"
        let fed = filter.filter(Self.line(restarted))
        XCTAssertEqual(stream(fed), "\(Self.esc)Ptm\(Self.esc)Ptmux;\(Self.esc)\(Self.esc)_Ga=T;"
            + "\(Self.payloadA)\(Self.payloadB)"
            + "\(Self.esc)\(Self.esc)\\\(Self.esc)\\\(Self.esc)[2K")
    }

    // MARK: Helpers

    private func assertTakenOut(_ frame: String, sequences: Int, line: UInt = #line) {
        var filter = TmuxPassthroughFilter()
        let fed = filter.filter(output(frame, around: Self.payloadB))
        XCTAssertEqual(stream(fed), Self.chunk(Self.payloadA, Self.payloadB) + frame, line: line)
        XCTAssertEqual(
            filter.takeCuts()[Self.pane], .init(sequences: sequences, bytes: frame.utf8.count), line: line
        )
    }

    private func output(_ frame: String, around payloadB: String) -> Data {
        Self.line(Self.chunk(Self.payloadA, payloadB, inserting: frame))
    }

    private static func line(_ text: String) -> Data {
        Data("%output %0 ".utf8) + TmuxKittyUploadScanner.controlEscaped(Data(text.utf8)) + Data("\n".utf8)
    }

    /// Pane 0's fed bytes, unescaped.
    private func stream(_ fed: Data) -> String {
        let header = Array("%output %0 ".utf8)
        var bytes: [UInt8] = []
        for line in fed.split(separator: UInt8(ascii: "\n")) where line.starts(with: header) {
            let payload = Array(line.dropFirst(header.count))
            var index = 0
            while index < payload.count {
                if payload[index] == UInt8(ascii: "\\"), index + 3 < payload.count,
                   let digits = String(bytes: payload[(index + 1)...(index + 3)], encoding: .ascii),
                   let value = UInt8(digits, radix: 8) {
                    bytes.append(value)
                    index += 4
                } else {
                    bytes.append(payload[index])
                    index += 1
                }
            }
        }
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            XCTFail("pane 0's bytes are not UTF-8")
            return ""
        }
        return text
    }
}
