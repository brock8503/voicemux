import XCTest
import UIKit
@testable import VoiceMux

/// A pasteboard that holds a picture or not, without the simulator's pasteboard server.
final class FakeComposerPasteboard: ComposerPasteboard {
    var hasImages = false
}

@MainActor
final class GhosttyComposerTextViewPasteTests: XCTestCase {
    // The test reads a fake pasteboard: the general one is a synchronous XPC call to the simulator's pasteboard
    // server, which once never returned and held a run for an hour.

    /// With edits allowed, a copied picture is offered for Paste and pasted as an attachment. Text on the clipboard
    /// is UITextView's own to offer and paste, as before, and it reads the general pasteboard, so no test here does.
    func testAPictureIsOfferedAndPastedWhenEditsAreAllowed() {
        let pasteboard = FakeComposerPasteboard()
        pasteboard.hasImages = true
        let textView = GhosttyComposerUITextView()
        textView.pasteboard = pasteboard
        var pastedAttachments = 0
        textView.onPasteAttachment = {
            pastedAttachments += 1
            return true
        }

        XCTAssertTrue(textView.allowsUserEdits)
        XCTAssertTrue(textView.canPerformAction(#selector(UITextView.paste(_:)), withSender: nil))
        textView.paste(nil)
        XCTAssertEqual(pastedAttachments, 1)
    }

    func testAPictureIsNotPastedWhileASendIsInFlight() {
        let pasteboard = FakeComposerPasteboard()
        pasteboard.hasImages = true
        let textView = GhosttyComposerUITextView()
        textView.pasteboard = pasteboard
        var pastedAttachments = 0
        textView.onPasteAttachment = {
            pastedAttachments += 1
            return true
        }
        let paste = #selector(UITextView.paste(_:))

        XCTAssertTrue(textView.canPerformAction(paste, withSender: nil), "A copied picture can be pasted.")

        textView.allowsUserEdits = false
        XCTAssertFalse(textView.canPerformAction(paste, withSender: nil))
        textView.paste(nil)
        XCTAssertEqual(pastedAttachments, 0, "A send in flight would drop a picture pasted meanwhile.")

        textView.allowsUserEdits = true
        textView.paste(nil)
        XCTAssertEqual(pastedAttachments, 1)
    }
}
