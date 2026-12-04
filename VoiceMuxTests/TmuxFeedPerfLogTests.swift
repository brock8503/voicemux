import Foundation
import XCTest

@testable import VoiceMux

/// With Detailed Logging on, the perf line for each batch tmux sends gives how long it waited and took to apply,
/// not the device's uptime.
@MainActor
final class TmuxFeedPerfLogTests: TmuxControllerTestCase {
    func testTheFeedLineGivesDurations() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let harness = try await readyController(
            listWindowsBody: Self.windowRecord(id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0",
                                               visibleLayout: "b7dd,83x44,0,0,0", name: "window-0"),
            expectedPaneCount: 1
        )
        let store = VoiceMuxLogger.shared.store
        store.clear()

        harness.controller.pump(Data("%output %0 hello\n".utf8))
        await drain(harness.controller)

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").filter { $0.contains(" tmuxFeed ") }
        XCTAssertEqual(lines.count, 1, "\(lines)")
        for key in ["wait_ms", "apply_ms"] {
            let value = lines.first.flatMap { line in
                line.split(separator: " ").first { $0.hasPrefix("\(key)=") }
                    .flatMap { Double($0.dropFirst(key.count + 1)) }
            }
            let milliseconds = try XCTUnwrap(value, "no \(key) in \(lines)")
            XCTAssertLessThan(milliseconds, 10_000, "\(key) is a clock reading, not a duration: \(lines)")
        }
    }
}
