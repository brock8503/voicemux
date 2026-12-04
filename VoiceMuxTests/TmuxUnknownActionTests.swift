import Foundation
import GhosttyKit
import XCTest

@testable import VoiceMux

/// A GhosttyKit newer than the app can report an action the app doesn't know. The session stays up and the log says
/// which, so the app and the framework needn't move in lockstep.
@MainActor
final class TmuxUnknownActionTests: TmuxControllerTestCase {
    func testAnUnknownActionIsLoggedAndTheSessionStaysUp() async throws {
        let states = UnknownActionStates()
        let harness = try await readyController(
            listWindowsBody: Self.windowRecord(id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0",
                                               visibleLayout: "b7dd,83x44,0,0,0", name: "window-0"),
            expectedPaneCount: 1,
            callbacks: .init(onState: { states.append("\($0)") })
        )
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let controller = harness.controller
        controller.queue.sync {
            controller.handleAction(ghostty_tmux_action_s(
                tag: ghostty_tmux_action_tag_e(rawValue: 9_999), value: ghostty_tmux_action_u()
            ))
        }
        await drain(controller)

        XCTAssertFalse(states.all.contains { $0.hasPrefix("detached") || $0.hasPrefix("closed") }, "\(states.all)")
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains(" warning tmux action.unknown tag=9999"), log)
    }
}

private final class UnknownActionStates: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.withLock { values } }
    func append(_ value: String) { lock.withLock { values.append(value) } }
}
