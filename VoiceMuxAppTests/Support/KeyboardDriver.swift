import UIKit
import XCTest

/// The software keyboard as the screen shows it. The M4 sims run with the hardware keyboard off, so a field that
/// takes the focus brings up the whole keyboard (335 points upright on an iPhone 17, in about 0.7 s); a keyboard
/// under 100 points is the hardware keyboard's bar alone, which no keyboard test can stand on, so the waits fail
/// loudly on one. Frames are the window's.
@MainActor
enum KeyboardDriver {
    private static var tokens: [NSObjectProtocol] = []
    private static var isShown = false
    private static var screenFrame = CGRect.null
    /// Notifications heard (shown, frame changes, hidden), for a failure's message.
    private static var heard = (shown: 0, changed: 0, hidden: 0)

    /// Starts listening, once, and forgets what an earlier test's keyboard did: `AppHarness.launch` calls it, before
    /// anything can bring the keyboard up. A test that ended with the keyboard up, its window gone before the
    /// keyboard's did-hide, would otherwise leave a frame the next test's wait could pass on.
    static func install() {
        isShown = false
        screenFrame = .null
        heard = (0, 0, 0)
        guard tokens.isEmpty else { return }
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil,
                                         queue: .main) { note in
            let frame = endFrame(note)
            MainActor.assumeIsolated { isShown = true; screenFrame = frame; heard.shown += 1 }
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil,
                                         queue: .main) { note in
            let frame = endFrame(note)
            MainActor.assumeIsolated { screenFrame = frame; heard.changed += 1 }
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil,
                                         queue: .main) { _ in
            MainActor.assumeIsolated { isShown = false; screenFrame = .null; heard.hidden += 1 }
        })
    }

    private nonisolated static func endFrame(_ note: Notification) -> CGRect {
        (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .null
    }

    /// The keyboard's frame in the window while it is up and on the window, else nil.
    static var frame: CGRect? {
        guard isShown, let window = AppHarness.root, !screenFrame.isNull else { return nil }
        let inWindow = window.convert(screenFrame, from: window.screen.coordinateSpace)
        let shown = inWindow.intersection(window.bounds)
        return shown.isNull || shown.height <= 0 ? nil : shown
    }

    /// Waits for the keyboard to be up and still, and gives its frame; fails, and gives nil, when it never comes,
    /// never holds still, or is no taller than 100 points.
    @discardableResult
    static func waitForShown(
        timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line
    ) -> CGRect? {
        waitForShown(timeout: timeout, reading: { frame }, file: file, line: line)
    }

    /// `waitForShown(timeout:)` on the frames `reading` gives, so a test can hand it made-up ones.
    static func waitForShown(
        timeout: TimeInterval, reading: () -> CGRect?, file: StaticString = #filePath, line: UInt = #line
    ) -> CGRect? {
        var last = CGRect.null
        let settled = AppHarness.spin(timeout: timeout) {
            guard let now = reading() else { return false }
            defer { last = now }
            return now == last && now.height > 100
        }
        guard let shown = reading() else {
            XCTFail("the software keyboard never came up (\(state))", file: file, line: line)
            return nil
        }
        // A bar never passes the wait's height check, so it lands here unsettled: say it's the bar first.
        guard isSoftwareKeyboard(shown, file: file, line: line) else { return nil }
        guard settled else {
            XCTFail("the keyboard never held still: last \(shown) (\(state))", file: file, line: line)
            return nil
        }
        return shown
    }

    /// Whether a shown keyboard's `frame` is the software keyboard's: taller than 100 points. Fails on one that
    /// isn't, the hardware keyboard's bar.
    static func isSoftwareKeyboard(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard frame.height <= 100 else { return true }
        XCTFail("the keyboard is \(frame.height) points tall, the hardware keyboard's bar, not the software "
                + "keyboard: \(frame) (\(state))", file: file, line: line)
        return false
    }

    /// What the driver has heard, for a failure's message.
    private static var state: String {
        "heard \(heard.shown) shown, \(heard.changed) frame changes, \(heard.hidden) hidden; last frame "
            + "\(screenFrame) in the screen; window key \(AppHarness.root?.isKeyWindow ?? false)"
    }

    /// Waits for the keyboard to go down, and fails if it stays.
    @discardableResult
    static func waitForHidden(
        timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let hidden = AppHarness.spin(timeout: timeout) { frame == nil }
        if !hidden { XCTFail("the keyboard stayed up: \(frame ?? .null)", file: file, line: line) }
        return hidden
    }
}
