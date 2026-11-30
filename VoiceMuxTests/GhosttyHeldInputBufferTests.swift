import Foundation
import XCTest
@testable import VoiceMux

final class GhosttyHeldInputBufferTests: XCTestCase {
    func testPrintableTextHeld() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data("git push".utf8))
        XCTAssertEqual(buffer.text, "git push")
    }

    /// A Return pressed offline sends nothing and is dropped; the text around it stays.
    func testReturnDropped() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data("ls\rpwd".utf8))
        XCTAssertEqual(buffer.text, "lspwd")
        buffer.append(Data("\n".utf8))
        XCTAssertEqual(buffer.text, "lspwd")
    }

    func testBackspaceEdits() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data("gitt\u{7f}".utf8))
        XCTAssertEqual(buffer.text, "git")
        buffer.append(Data([0x08]))
        XCTAssertEqual(buffer.text, "gi")
    }

    func testBackspaceOnEmptyDoesNothing() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data([0x7f, 0x7f]))
        XCTAssertEqual(buffer.text, "")
        buffer.append(Data("a".utf8))
        XCTAssertEqual(buffer.text, "a")
    }

    func testControlAndEscapeSequencesDropped() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data("\u{1b}[A\u{1b}[B\u{1b}[C\u{1b}[D".utf8))
        buffer.append(Data("\u{1b}OA".utf8))
        buffer.append(Data([0x03]))
        buffer.append(Data("\u{1b}".utf8))
        XCTAssertEqual(buffer.text, "")
        // An escape split across two writes is still an escape sequence.
        buffer.append(Data("\u{1b}[".utf8))
        buffer.append(Data("1;5Cok".utf8))
        XCTAssertEqual(buffer.text, "ok")
    }

    func testTakeEmpties() {
        var buffer = GhosttyHeldInputBuffer()
        buffer.append(Data("abc".utf8))
        XCTAssertEqual(buffer.take(), "abc")
        XCTAssertEqual(buffer.text, "")
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.take(), "")
    }
}
