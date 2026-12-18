import Foundation
import XCTest

@testable import VoiceMux

/// A reply whose guard line never comes, or never reads as one, would leave the framing in the reply for good and
/// hide every notification after it. After `TmuxControlLineFraming.replyLimit` in one reply it leaves it.
final class TmuxControlStuckReplyTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    func testAReplyOpenPastTheLimitIsLeft() {
        var framing = TmuxControlLineFraming()
        let limit = TmuxControlLineFraming.replyLimit
        XCTAssertEqual(text(framing.notifications(in: Data("%begin 1 1 1\nbody\n".utf8), now: 5 * second)), "")
        XCTAssertEqual(
            text(framing.notifications(in: Data("%end x\n%sessions-changed\n".utf8), now: 5 * second + limit)), "",
            "still the reply at the limit"
        )
        XCTAssertEqual(
            text(framing.notifications(in: Data("%end y\n%sessions-changed\n".utf8), now: 5 * second + limit + 1)),
            "%end y\n%sessions-changed\n"
        )
        XCTAssertTrue(framing.acceptsLine)
    }

    /// The limit counts from each reply's own `%begin`, so a long run of short replies never trips it.
    func testEachReplyIsTimedFromItsOwnBegin() {
        var framing = TmuxControlLineFraming()
        let limit = TmuxControlLineFraming.replyLimit
        _ = framing.notifications(in: Data("%begin 1 1 1\n%end 1 1 1\n".utf8), now: 0)
        _ = framing.notifications(in: Data("%begin 2 2 1\n".utf8), now: limit)
        XCTAssertEqual(
            text(framing.notifications(in: Data("%sessions-changed\n%end 2 2 1\n%exit\n".utf8), now: limit + second)),
            "%exit\n"
        )
    }

    private func text(_ data: Data) -> String { String(bytes: data, encoding: .utf8) ?? "<not UTF-8>" }
}
