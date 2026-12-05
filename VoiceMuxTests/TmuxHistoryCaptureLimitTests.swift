import Foundation
import XCTest

@testable import VoiceMux

/// A pane whose history is coloured cell by cell answers the attach's history capture with more than the parser
/// keeps (tmux 3.6a sends 1.77 MB for 2,000 such rows at 83 columns, and the attach asks for 5,000). The session
/// still attaches, the history is captured again with half the rows, so the pane keeps its newest history rather
/// than none, and the log says what was lost.
@MainActor
final class TmuxHistoryCaptureLimitTests: TmuxControllerTestCase {
    /// The pane-state scan's line for pane 0: 83 by 44 at the prompt, with 5,000 rows of history.
    static let paneState = "%0;83;44;0;0;1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;5000;0;43;8,16;zsh;/tmp\n"

    func testAnOversizedHistoryCaptureIsRetriedWithFewerRows() async throws {
        let states = StateLog()
        let harness = try await hydratingController(
            listWindowsBody: Self.windowRecord(id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0",
                                               visibleLayout: "b7dd,83x44,0,0,0", name: "window-0"),
            expectedPaneCount: 1,
            callbacks: .init(onState: { states.append("\($0)") })
        )
        var row = ""
        for column in 0..<82 { row += "\u{1b}[38;5;\(column % 256)m\(Character(UnicodeScalar(97 + column % 26)!))" }
        let history = String(repeating: row + "\u{1b}[0m\n", count: 2_200)
        XCTAssertGreaterThan(history.utf8.count, 1_800_000)
        var captured = false
        let replies = harness.hydrationCommands.enumerated().map { index, command -> String in
            let number = harness.firstHydrationCommandNumber + index
            let isHistory = command.contains("capture-pane -p -e -N -q -S -\(TmuxSessionController.historyLineLimit)")
            captured = captured || isHistory
            let body: String
            if isHistory {
                body = history
            } else if command.hasPrefix("list-panes") && command.contains("#{history_size}") {
                body = Self.paneState
            } else {
                body = ""
            }
            return "%begin \(number) \(number) 1\n\(body)%end \(number) \(number) 1\n"
        }.joined()
        XCTAssertTrue(captured, "no history capture in \(harness.hydrationCommands)")

        let store = VoiceMuxLogger.shared.store
        store.clear()
        harness.controller.pump(Data(replies.utf8))
        await drain(harness.controller)

        XCTAssertEqual(states.all.last, "ready", "\(states.all)")
        let writes = harness.recorder.takeStrings().joined()
        XCTAssertTrue(writes.contains("capture-pane -p -e -N -q -S -2500 -E -1 -t %0"), writes)

        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let dropped = log.split(separator: "\n").first { $0.contains(" history.dropped ") }.map(String.init) ?? ""
        XCTAssertTrue(dropped.contains(" warning terminal history.dropped reason=reply_too_large pane=0 "
            + "requested_rows=5000 kept_rows=2500 bytes="), log)
        let bytes = dropped.split(separator: " ").first { $0.hasPrefix("bytes=") }.flatMap { Int($0.dropFirst(6)) }
        XCTAssertGreaterThan(bytes ?? 0, 1_048_576, dropped)
    }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.withLock { values } }
    func append(_ value: String) { lock.withLock { values.append(value) } }
}
