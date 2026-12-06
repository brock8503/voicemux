import Foundation
import XCTest

@testable import VoiceMux

final class TmuxControlLineFramingTests: XCTestCase {
    func testALineCanBeAddedAtTheStartAndAfterEachLine() {
        var framing = TmuxControlLineFraming()
        XCTAssertTrue(framing.acceptsLine)
        framing.scan(Data("%output %0 abc".utf8))
        XCTAssertFalse(framing.acceptsLine)
        framing.scan(Data("def\n%output %1 x\n".utf8))
        XCTAssertTrue(framing.acceptsLine)
    }

    func testNoLineIsAddedInsideAReply() {
        var framing = TmuxControlLineFraming()
        framing.scan(Data("%begin 4 4 1\nline one\n".utf8))
        XCTAssertFalse(framing.acceptsLine)
        framing.scan(Data("%en".utf8))
        framing.scan(Data("d 4 4 1\n".utf8))
        XCTAssertTrue(framing.acceptsLine)
        framing.scan(Data("%begin 5 5 1\n%error 5 5 1\n".utf8))
        XCTAssertTrue(framing.acceptsLine)
    }

    /// A reply's body that starts like a notification doesn't end the reply: only `%end` and `%error` do.
    func testAReplysBodyDoesNotEndIt() {
        var framing = TmuxControlLineFraming()
        framing.scan(Data("%begin 6 6 1\n%output %0 x\n%endless\n".utf8))
        XCTAssertFalse(framing.acceptsLine)
    }
}
