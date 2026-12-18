import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

/// Text set from outside (dictation's words after Stop, a restored draft) puts the caret after it; the field shows
/// the caret even without the keyboard, so the newest words are in view rather than the first lines.
@MainActor
final class ComposerFieldShowsCaretTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        super.tearDown()
    }

    func testTextSetWithoutTheKeyboardScrollsToTheCaret() throws {
        let host = hosted(field("Let's go."))

        host.rootView = field(Self.long)
        try assertShowsCaret(in: host)
    }

    /// After Stop the draft is set while the clear button is still hidden, then the button comes in and the lines
    /// wrap short of it, which moves the caret down a line or more.
    func testTheCaretStaysInViewWhenTheClearButtonRewrapsTheText() throws {
        let host = hosted(field("Let's go."))

        host.rootView = field(Self.long)
        settle(host)
        host.rootView = field(Self.long, trailingInset: Self.clearButtonRoom)
        try assertShowsCaret(in: host)
    }

    /// About the room the clear button takes (its own type is private to the compose bar).
    private static let clearButtonRoom: CGFloat = 44
    private static let long = (1...40).map { "Line \($0) of the words heard while dictating." }.joined(separator: " ")

    private func hosted(_ root: AnyView) -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        host.view.layoutIfNeeded()
        return host
    }

    private func settle(_ host: UIHostingController<AnyView>) {
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func assertShowsCaret(in host: UIHostingController<AnyView>) throws {
        settle(host)
        let textView = try XCTUnwrap(descendant(of: host.view))
        XCTAssertFalse(textView.isFirstResponder)
        XCTAssertTrue(textView.isScrollEnabled, "the text didn't outgrow the field")
        let caret = textView.caretRect(for: textView.endOfDocument)
        let visible = CGRect(origin: textView.contentOffset, size: textView.bounds.size)
        XCTAssertGreaterThan(caret.minY, textView.bounds.height, "the words outgrew the field")
        let shown = "\(visible.minY)...\(visible.maxY)"
        XCTAssertTrue(visible.contains(caret), "the field shows \(shown), not the caret at \(caret.minY)")
    }

    private func field(_ text: String, trailingInset: CGFloat = 0) -> AnyView {
        AnyView(GhosttyComposerTextView(
            text: .constant(text),
            spelling: ComposerSpellingModel(),
            caretColor: .tintColor,
            allowsUserEdits: true,
            wantsFirstResponder: false,
            activationToken: 0,
            responderHandoff: GhosttyKeyboardResponderHandoff(),
            onFocusRequest: {},
            onResponderAttached: {},
            onPasteAttachment: nil,
            identifier: "field",
            spellingIdentifier: "spelling",
            accessibilityLabel: "Message",
            isDimmed: false,
            onHardwareReturn: nil,
            tracksExternalTextInput: false,
            onEndEditing: nil,
            trailingInset: trailingInset
        )
        .frame(width: 360))
    }

    private func descendant(of root: UIView) -> GhosttyComposerUITextView? {
        for view in root.subviews {
            if let found = view as? GhosttyComposerUITextView { return found }
            if let found = descendant(of: view) { return found }
        }
        return nil
    }
}
