import XCTest
@testable import VoiceMux

/// A pasteboard that counts its changes as UIKit's does, without the simulator's clipboard.
final class FakePasteboard: TerminalPasteboard {
    private(set) var changeCount = 0
    /// Every string the pasteboard took, in order.
    private(set) var writes: [String] = []
    private var stored: String?

    var string: String? {
        get { stored }
        set {
            stored = newValue
            if let newValue { writes.append(newValue) }
            changeCount += 1
        }
    }

    /// Another app put something on the clipboard.
    func changeElsewhere() {
        stored = "elsewhere"
        changeCount += 1
    }
}

@MainActor
final class TerminalClipboardTests: XCTestCase {
    func testAWriteGoesInAndRepeatingItIsADuplicateUntilTheClipboardChanges() {
        let pasteboard = FakePasteboard()
        let clipboard = TerminalClipboard(pasteboard: pasteboard)

        XCTAssertTrue(clipboard.write("one"))
        XCTAssertEqual(pasteboard.string, "one")
        XCTAssertFalse(clipboard.write("one"), "the clipboard already held it")
        XCTAssertTrue(clipboard.write("two"))
        XCTAssertTrue(clipboard.write("one"), "the clipboard held other text")

        pasteboard.changeElsewhere()
        XCTAssertTrue(clipboard.write("one"), "another app changed the clipboard since")
        XCTAssertEqual(pasteboard.writes, ["one", "two", "one", "one"])
    }
}

@MainActor
final class GhosttyTerminalNoticeTests: XCTestCase {
    /// A failed command is a toast, and an event the screen reacts to once.
    func testAFailureIsAToastAndAnEvent() {
        var changes = 0
        let toasts = VoiceMuxToastQueue(announce: { _ in })
        let notice = GhosttyTerminalNotice(toasts: toasts) { changes += 1 }

        notice.presentFailure("Couldn’t split pane")
        XCTAssertEqual(toasts.current?.message, "Couldn’t split pane")
        XCTAssertEqual(toasts.current?.severity, .error)
        XCTAssertEqual(notice.event?.message, "Couldn’t split pane")
        XCTAssertEqual(changes, 1)

        let first = notice.event
        notice.presentFailure("Couldn’t split pane")
        XCTAssertNotEqual(notice.event, first, "each failure is its own event")
        XCTAssertEqual(toasts.current?.count, 2)
    }
}
