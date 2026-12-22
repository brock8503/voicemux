import UIKit
import XCTest
@testable import VoiceMux

/// Reconnects on the simulated tmux: the location bar's window through a slow one (was
/// ReconnectLocationTitleUITests). It reads the probes the UI test read, in process.
@MainActor
final class RedrawReconnectAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    // MARK: Location bar

    /// A reconnect builds the terminal's screen again with a terminal that knows no window or pane names yet. Over
    /// a slow link it learns them well after its screen is up, with the reconnect's history: the location bar keeps
    /// the session's last location until then, so it never drops to the session's name alone and comes back.
    func testTheLocationBarKeepsItsWindowThroughASlowReconnect() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_NETWORK": "seed=3,latency=1200-1200",
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"editor","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "50",
            // The connection drops this long after the attach; the app reconnects by itself.
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "8"
        ])
        Sched2.button("terminal.navigation.title", timeout: 20)
        XCTAssertTrue(AppHarness.spin(timeout: 20) { Self.windowLabel == "editor" }, "the bar never showed editor")
        XCTAssertNotNil(AXDriver.waitFor("terminal.status.reconnecting", timeout: 30), "the connection never dropped")
        // Every label the window segment shows from the drop until well after the reconnect.
        var labels: [String] = []
        var reconnectedAt: Date?
        AppHarness.spin(timeout: 60) {
            labels.append(Self.windowLabel ?? "<none>")
            if reconnectedAt == nil, AXDriver.find("terminal.status.reconnecting") == nil { reconnectedAt = Date() }
            return reconnectedAt.map { Date().timeIntervalSince($0) > 8 } ?? false
        }
        add(XCTAttachment(string: labels.joined(separator: "\n")))
        XCTAssertNotNil(reconnectedAt, "the session never reconnected")
        XCTAssertGreaterThan(labels.count, 5, "too few samples to tell")
        XCTAssertEqual(Set(labels), ["editor"], "the window segment changed through the reconnect: \(Set(labels))")
    }

    /// The window segment's label, read only from a button, as the UI test's `app.buttons` query found it.
    private static var windowLabel: String? {
        AXDriver.find("terminal.navigation.title")
            .flatMap { Sched2.isButton($0) ? $0.accessibilityLabel : nil }
    }
}
