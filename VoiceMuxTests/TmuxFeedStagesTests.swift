import Foundation
import XCTest

@testable import VoiceMux

/// A slow feed apply says which of its stages took the time; a fast one says nothing.
@MainActor
final class TmuxFeedStagesTests: XCTestCase {
    private func loggedSlowLines(_ stages: FeedStages) -> [Substring] {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store
        store.clear()
        stages.logIfSlow(bytes: 1056, received: 2_400_000, longestLine: 2_398_000)
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").filter { $0.contains(" tmuxFeed.slow ") }
    }

    func testASlowApplyLogsEachStagesDuration() {
        var stages = FeedStages()
        stages.filtered = stages.start + 400_000
        stages.scanned = stages.start + 1_000_000
        stages.fed = stages.start + 251_000_000
        stages.restored = stages.fed
        stages.drained = stages.fed + 2_000_000
        let lines = loggedSlowLines(stages)
        XCTAssertEqual(lines.count, 1, "\(lines)")
        let line = String(lines.first ?? "")
        let fields = [
            "bytes=1056", "received=2400000", "longest_line=2398000", "scan_ms=1.000", "filter_ms=0.400",
            "scanners_ms=0.600", "feed_ms=250.000", "restore_ms=0.000", "drain_ms=2.000", "total_ms=253.000"
        ]
        for field in fields {
            XCTAssertTrue(line.contains(field), "no \(field) in \(line)")
        }
    }

    func testAFastApplyLogsNothing() {
        var stages = FeedStages()
        stages.scanned = stages.start + 1_000_000
        stages.fed = stages.start + 10_000_000
        stages.restored = stages.fed
        stages.drained = stages.fed + 1_000_000
        XCTAssertEqual(loggedSlowLines(stages), [])
    }
}
