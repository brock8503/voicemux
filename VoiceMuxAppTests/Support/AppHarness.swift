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

    /// Shows the app as a launch with `environment` (and VOICEMUX_UI_TESTING=1) would.
    static func launch(_ environment: [String: String]) {
        AXDriver.enableAccessibility()
        for key in keys { unsetenv(key) }
        var all = environment
        all["VOICEMUX_UI_TESTING"] = "1"
        for (key, value) in all { setenv(key, value, 1) }
        keys = Set(all.keys)
        TestReset.all()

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
        // Outside the app's own WindowGroup, scenePhase reads .background, and the app holds its terminals back.
        let rootView = RootView(dependencies: VoiceMuxAppDependencies.launch()).environment(\.scenePhase, .active)
        next.rootViewController = UIHostingController(rootView: rootView)
        next.makeKeyAndVisible()
        window = next
    }

    /// Opens the seeded server's tmux session, as `launchSeededSimulatorTerminal` does, and waits for input.
    static func launchSeededSimulatorTerminal(_ environment: [String: String] = [:]) {
        var all = seededServerEnvironment.merging(environment) { _, new in new }
        all["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        launch(all)
        XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 15), "the terminal never opened")
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "the terminal's input never got ready")
    }

    static func tearDown() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        for key in keys { unsetenv(key) }
        keys = []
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
