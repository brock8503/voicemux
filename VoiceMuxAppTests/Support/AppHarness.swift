import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

/// The app, launched again inside the test's own process: each launch sets the process environment a UI test would
/// pass, puts back what the app read once per launch (`TestReset`), and shows a new RootView in a new window.
@MainActor
enum AppHarness {
    private static var keys: Set<String> = []
    private static var window: UIWindow?

    /// `VoiceMuxUITestCase.seededServerEnvironment`: one saved server on the simulated tmux.
    static let seededServerEnvironment = [
        "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
        "VOICEMUX_DEBUG_SERVER_NAME": "UI Test Server",
        "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
        "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
        "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
        "VOICEMUX_DEBUG_TMUX_SESSION": "ui-test"
    ]

    /// The model the shown RootView keeps.
    static var model: VoiceMuxRootModel? { VoiceMuxRootModel.launchedForInProcessTests }

    static var root: UIWindow? { window }

    /// The scene's shown windows that take a finger, topmost first, as the screen's hit test meets them. The text
    /// effects and keyboard windows are left out: after a test has typed, the text effects window stays over the
    /// app and answers every point with an empty view, which never stands in a finger's way on the screen.
    static var touchableWindows: [UIWindow] {
        (window?.windowScene?.windows ?? []).filter {
            let name = String(describing: Swift.type(of: $0))
            return !$0.isHidden && $0.isUserInteractionEnabled
                && !name.contains("TextEffects") && !name.contains("Keyboard")
        }.sorted { $0.windowLevel > $1.windowLevel }
    }

    /// Shows the app as a launch with `environment` (and VOICEMUX_UI_TESTING=1) would, at `contentSize` when given
    /// (as XCUITest's `-UIPreferredContentSizeCategoryName` launch argument: the app-wide size, the window's
    /// trait and SwiftUI's environment).
    static func launch(_ environment: [String: String], contentSize: UIContentSizeCategory? = nil) {
        AXDriver.enableAccessibility()
        FailureCapture.install()
        KeyboardDriver.install()
        for key in keys { unsetenv(key) }
        var all = environment
        all["VOICEMUX_UI_TESTING"] = "1"
        for (key, value) in all { setenv(key, value, 1) }
        keys = Set(all.keys)
        ContentSizeOverride.category = contentSize
        TestReset.all()
        // The agent's debug probes outlive a test in process, unlike a relaunched app: start each launch empty.
        AgentDebugProbeModel.shared.setControlCalls([])
        _ = AgentDebugProbeModel.shared.beginTransport()

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return XCTFail("no window scene")
        }
        // The host's own launch window, and the last test's, lose their RootView too: a hidden one could make a model
        // after TestReset and be the one `model` names.
        for old in scene.windows where old.rootViewController != nil && !isSystemWindow(old) {
            old.isHidden = true
            old.rootViewController = nil
        }
        let next = UIWindow(windowScene: scene)
        if let contentSize { next.traitOverrides.preferredContentSizeCategory = contentSize }
        // Outside the app's own WindowGroup, scenePhase reads .background, and the app holds its terminals back.
        let rootView = RootView(dependencies: VoiceMuxAppDependencies.launch()).environment(\.scenePhase, .active)
        if let contentSize, let size = DynamicTypeSize(contentSize) {
            // SwiftUI's text (the app's Font.custom(relativeTo:)) follows the environment; UIKit's, the trait.
            next.rootViewController = UIHostingController(rootView: rootView.environment(\.dynamicTypeSize, size))
        } else {
            next.rootViewController = UIHostingController(rootView: rootView)
        }
        next.makeKeyAndVisible()
        window = next
    }

    /// Opens the seeded server's tmux session, as `launchSeededSimulatorTerminal` does, and waits for input.
    static func launchSeededSimulatorTerminal(
        _ environment: [String: String] = [:], contentSize: UIContentSizeCategory? = nil
    ) {
        var all = seededServerEnvironment.merging(environment) { _, new in new }
        all["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        launch(all, contentSize: contentSize)
        XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 15), "the terminal never opened")
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "the terminal's input never got ready")
    }

    /// Waits while a presentation, dismissal or push is under way: UIKit drops touches until it ends, which can
    /// be after the elements on the way in have stopped moving.
    @discardableResult
    static func waitForTransitions(timeout: TimeInterval = 3) -> Bool {
        spin(timeout: timeout) { !isTransitioning(window?.rootViewController) }
    }

    private static func isTransitioning(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        if controller.transitionCoordinator != nil { return true }
        if controller.children.contains(where: isTransitioning) { return true }
        return isTransitioning(controller.presentedViewController)
    }

    /// The window as drawn, with the app's own windows above it (the toast's) over it, as the screen shows them.
    static func screenshot() -> UIImage? {
        guard let window else { return nil }
        spin(timeout: 0.3)
        let above = (window.windowScene?.windows ?? []).filter {
            $0 !== window && !$0.isHidden && $0.windowLevel >= window.windowLevel
                && !String(describing: Swift.type(of: $0)).contains("Keyboard")
        }.sorted { $0.windowLevel < $1.windowLevel }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            for other in above {
                other.drawHierarchy(in: other.convert(other.bounds, to: window), afterScreenUpdates: true)
            }
        }
    }

    /// The window as drawn, kept with the test's results under `name`.
    static func attachScreenshot(_ name: String, to test: XCTestCase) {
        guard let image = screenshot() else { return }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }

    static func tearDown() {
        restoreOrientation()
        // A test's terminals outlive its window in process: their sessions went on drawing off screen and logging
        // into the next tests' events (`pane.cleared reason=off_screen`, `clientSize.policy`). With the window gone
        // (no view asks for a runtime after), end them as a failed launch does, runtimes then sessions, as the UI
        // test's relaunch ends its process, and give their stops a moment to finish.
        let running = model
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        if let running, !running.terminalRuntimes.isEmpty {
            running.stopAllTerminalRuntimes()
            running.updateActiveSessions { $0.removeAll() }
            spin(timeout: 0.5)
        }
        for key in keys { unsetenv(key) }
        keys = []
        ContentSizeOverride.category = nil
    }

    private static func isSystemWindow(_ window: UIWindow) -> Bool {
        let name = String(describing: type(of: window))
        return name.contains("Keyboard") || name.contains("TextEffects")
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes, looking every 0.05 s.
    @discardableResult
    static func spin(timeout: TimeInterval, until condition: () -> Bool = { false }) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }
}
