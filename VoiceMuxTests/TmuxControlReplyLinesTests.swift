import Foundation
import XCTest

@testable import VoiceMux

/// A command's reply (`%begin` to its `%end` or `%error`) carries raw text: a capture of a pane that shows tmux's own
/// protocol (`tmux -C` run in it) brings lines shaped like notifications. `TmuxControlLineFraming.notifications(in:)`
/// gives the stream without them, for the scanners that read notifications.
final class TmuxControlReplyLinesTests: XCTestCase {
    func testAReplysLinesAreTakenOut() {
        var framing = TmuxControlLineFraming()
        let stream = "%output %0 a\n%begin 7 7 1\n%session-renamed $0 bogus\n%sessions-changed\n%end 7 7 1\n"
            + "%sessions-changed\n"
        XCTAssertEqual(text(framing.notifications(in: Data(stream.utf8))), "%output %0 a\n%sessions-changed\n")
        XCTAssertTrue(framing.acceptsLine)
    }

    func testAStreamWithoutRepliesComesBackWhole() {
        var framing = TmuxControlLineFraming()
        let stream = Data("%output %0 abc\n%session-renamed $0 work\n%output %1 x".utf8)
        XCTAssertEqual(framing.notifications(in: stream), stream)
        XCTAssertEqual(text(framing.notifications(in: Data("yz\n".utf8))), "yz\n")
    }

    /// The chunks split lines anywhere, `%begin` and `%end` included.
    func testARepliesSplitAnywhereIsTakenOut() {
        let stream = "%out\n%begin 8 8 1\n%pause %3\n%output %3 x\n%end 8 8 1\n%continue %3\n"
        let bytes = Array(stream.utf8)
        for size in 1...bytes.count {
            var framing = TmuxControlLineFraming()
            var kept = ""
            for start in stride(from: 0, to: bytes.count, by: size) {
                kept += text(framing.notifications(in: Data(bytes[start..<min(start + size, bytes.count)])))
            }
            XCTAssertEqual(kept, "%out\n%continue %3\n", "chunks of \(size)")
        }
    }

    /// Only a line shaped as tmux's guard ends a reply, as GhosttyKit's parser reads it: `%end` or `%error` and
    /// three numbers. A pane's text such as `%end of file` stays in the reply.
    func testOnlyAGuardShapedLineEndsAReply() {
        var framing = TmuxControlLineFraming()
        let stream = "%begin 9 9 1\n%end of file\n%error 1 2\n%end 1 2 3 4\n%sessions-changed\n%error 9 9 1\r\n"
            + "%sessions-changed\n"
        XCTAssertEqual(text(framing.notifications(in: Data(stream.utf8))), "%sessions-changed\n")
    }

    func testAnErrorEndsAReply() {
        var framing = TmuxControlLineFraming()
        let stream = Data("%begin 1 1 1\nbad\n%error 1 1 1\n%exit\n".utf8)
        XCTAssertEqual(text(framing.notifications(in: stream)), "%exit\n")
    }

    private func text(_ data: Data) -> String { String(bytes: data, encoding: .utf8) ?? "<not UTF-8>" }
}
