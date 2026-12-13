import UIKit
import XCTest

@testable import VoiceMux

/// A pane switch turns terminal input off until the next pane's surface takes it. The keyboard stays up through
/// that gap and goes only if input stays off.
@MainActor
final class ResponderDisabledResignGraceTests: XCTestCase {
    func testInputBackWithinTheGraceKeepsTheKeyboardUp() async {
        let (view, window) = hostedResponder(grace: .milliseconds(500))
        defer { dismiss(view, window) }
        update(view, enabled: true, wanted: true)
        let becameFirstResponder = await waitUntil { view.isFirstResponder }
        XCTAssertTrue(becameFirstResponder)

        update(view, enabled: false, wanted: false)
        let resignedInTheGap = await waitUntil(timeout: 0.1) { !view.isFirstResponder }
        update(view, enabled: true, wanted: true)
        let resignedAfter = await waitUntil(timeout: 0.7) { !view.isFirstResponder }

        XCTAssertFalse(resignedInTheGap, "a pane switch's gap hid the keyboard")
        XCTAssertFalse(resignedAfter, "the keyboard went after input came back")
    }

    func testInputThatStaysOffResignsAfterTheGrace() async {
        let (view, window) = hostedResponder(grace: .milliseconds(150))
        defer { dismiss(view, window) }
        update(view, enabled: true, wanted: true)
        let becameFirstResponder = await waitUntil { view.isFirstResponder }
        XCTAssertTrue(becameFirstResponder)

        update(view, enabled: false, wanted: false)
        let resignedEarly = await waitUntil(timeout: 0.05) { !view.isFirstResponder }
        let resigned = await waitUntil { !view.isFirstResponder }

        XCTAssertFalse(resignedEarly)
        XCTAssertTrue(resigned)
    }

    func testANoLongerWantedKeyboardStillGoesAtOnce() async {
        let (view, window) = hostedResponder(grace: .seconds(5))
        defer { dismiss(view, window) }
        update(view, enabled: true, wanted: true)
        let becameFirstResponder = await waitUntil { view.isFirstResponder }
        XCTAssertTrue(becameFirstResponder)

        update(view, enabled: true, wanted: false)
        let resigned = await waitUntil(timeout: 0.5) { !view.isFirstResponder }

        XCTAssertTrue(resigned)
    }

    private func hostedResponder(grace: Duration) -> (GhosttyTerminalResponderUIView, UIWindow) {
        let view = GhosttyTerminalResponderUIView(trackpadDriver: GhosttyKeyboardCursorTrackpadDriver())
        view.disabledResign.grace = grace
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(view)
        window.makeKeyAndVisible()
        return (view, window)
    }

    private func dismiss(_ view: GhosttyTerminalResponderUIView, _ window: UIWindow) {
        _ = view.resignFirstResponder()
        view.removeFromSuperview()
        window.isHidden = true
        window.rootViewController = nil
    }

    private func update(_ view: GhosttyTerminalResponderUIView, enabled: Bool, wanted: Bool) {
        view.update(
            isEnabled: enabled,
            wantsFirstResponder: wanted,
            activationToken: 1,
            sendText: { _ in true },
            sendPaste: { _ in true },
            sendKeyEvent: { _ in true }
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 1,
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
