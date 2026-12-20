import UIKit
import XCTest

/// The software keyboard as the screen shows it, in process: its end frame from UIKit's keyboard notifications (the
/// frame the app is told, the keyboard's real top), not the app's own inset. It is "up" as the UI tests'
/// `isSoftwareKeyboardOnScreen` says: taller than 100 pt and on the screen, so a hardware keyboard's bar is down.
@MainActor
enum KeyboardAppProbe {
    private static var observers: [NSObjectProtocol] = []
    private static var endFrame: CGRect?

    /// Starts following the keyboard's notifications; once per process, before the first launch shows one.
    static func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                MainActor.assumeIsolated { endFrame = frame }
            })
        }
        let hidden = UIResponder.keyboardDidHideNotification
        observers.append(center.addObserver(forName: hidden, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { endFrame = nil }
        })
    }

    /// The keyboard's frame on the screen while it is up, else nil.
    static var frame: CGRect? {
        guard let endFrame, let screen = AppHarness.root?.bounds, endFrame.height > 100,
              endFrame.intersects(screen), endFrame.minY < screen.maxY - 1
        else { return nil }
        return endFrame
    }

    static var isUp: Bool { frame != nil }

    /// Whether the keyboard is up (or down) as `wanted` within `timeout`, and has stayed so for `stableFor` seconds
    /// (the UI tests' `waitForKeyboardPresence(_:stableFor:)`).
    @discardableResult
    static func waitForUp(_ wanted: Bool = true, timeout: TimeInterval = 8, stableFor: TimeInterval = 0) -> Bool {
        var matchingSince: Date?
        return AppHarness.spin(timeout: timeout + stableFor) {
            guard isUp == wanted else {
                matchingSince = nil
                return false
            }
            let now = Date()
            matchingSince = matchingSince ?? now
            return now.timeIntervalSince(matchingSince ?? now) >= stableFor
        }
    }

    /// The keyboard from the toolbar's keyboard button, a real touch, when it isn't up.
    static func show(file: StaticString = #filePath, line: UInt = #line) {
        guard !isUp else { return }
        TouchDriver.tap("terminal.keyboard")
        XCTAssertTrue(waitForUp(timeout: 8), "the keyboard didn't come up", file: file, line: line)
    }

    /// Whether the keys would reach `key`'s text input, as XCUITest's typeText needs: the keyboard is up, the input is
    /// the first responder, and `terminal.keyboard.continuity` names `owner` ("terminal" or "composer") as the
    /// keyboard's owner, within 3 s. Typing in process inserts the text straight into the input, so it proves none of
    /// this itself.
    @discardableResult
    static func assertOwned(
        by owner: String, input key: String, file: StaticString = #filePath, line: UInt = #line
    ) -> (UIView & UITextInput)? {
        var input: (UIView & UITextInput)?
        var fields: [String: String] = [:]
        let owned = AppHarness.spin(timeout: 3) {
            input = AXDriver.textInput(key)
            fields = parseProbePairs(AXDriver.find("terminal.keyboard.continuity")?.accessibilityValue ?? "")
            return isUp && input?.isFirstResponder == true && fields["owner"] == owner
        }
        guard owned else {
            XCTFail(
                "the keys wouldn't reach \(key): keyboard up \(isUp), first responder "
                    + "\(input?.isFirstResponder == true), continuity \(fields)",
                file: file, line: line
            )
            return nil
        }
        return input
    }

    /// The keyboard down from the toolbar's keyboard button, when it is up.
    static func hide(file: StaticString = #filePath, line: UInt = #line) {
        guard isUp else { return }
        TouchDriver.tap("terminal.keyboard")
        XCTAssertTrue(waitForUp(false, timeout: 5), "the keyboard didn't go down", file: file, line: line)
    }
}
