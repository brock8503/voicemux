import XCTest

@testable import VoiceMux

/// A switch to another pane of a zoomed window recaptures the arriving pane in the same write. A pane with history of
/// its own has its screens captured first and keeps that history: tmux's history, up to `historyLineLimit` rows, then
/// follows without holding the pane, so the switch shows after one small round trip.
final class TmuxZoomedSwitchScreenFirstTests: TmuxControllerTestCase {
    private static let historyCapture = "capture-pane -p -e -N -q -S -\(TmuxSessionController.historyLineLimit) -E -1"

    func testAZoomedSwitchToAPaneWithHistoryCapturesItsScreensWithoutItsHistory() async throws {
        let harness = try await readyController(historyFor: 1)

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        let sent = harness.recorder.takeStrings().joined()
        XCTAssertTrue(sent.hasPrefix("select-pane -Z -t %1\n"), sent)
        XCTAssertTrue(sent.contains("capture-pane -p -e -N -q -t %1"), "the screen wasn't recaptured: \(sent)")
        XCTAssertFalse(sent.contains("\(Self.historyCapture) -t %1"), "the history came before the screens: \(sent)")
    }

    /// A pane with no history of its own has nothing to keep: its recapture takes tmux's history as before.
    func testAZoomedSwitchToAPaneWithoutHistoryCapturesItWhole() async throws {
        let harness = try await readyController(historyFor: nil)

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])
    }

    /// The three-pane zoomed window attached, the pane-state scan and `pane`'s history capture answered with 60 rows
    /// of history that the 44-row pane keeps as its own.
    private func readyController(historyFor pane: Int?) async throws -> ReadyControllerHarness {
        let harness = try await hydratingController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let history = pane.map { "\(Self.historyCapture) -t %\($0)" }
        let rows = (1...60).map { "older row \($0)\n" }.joined()
        let replies = harness.hydrationCommands.enumerated().map { index, command in
            let number = harness.firstHydrationCommandNumber + index
            var body = command == history ? rows : ""
            if let pane, command.hasPrefix("list-panes") { body = Self.paneState(pane) }
            return "%begin \(number) \(number) 1\n\(body)%end \(number) \(number) 1\n"
        }
        harness.controller.pump(Data(replies.joined().utf8))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
        return ReadyControllerHarness(
            runtime: harness.runtime,
            controller: harness.controller,
            recorder: harness.recorder,
            nextCommandNumber: harness.firstHydrationCommandNumber + harness.hydrationCommandCount
        )
    }

    /// A 27x44 primary-screen pane as tmux reports its state, with 60 rows of history.
    private static func paneState(_ pane: Int) -> String {
        "%\(pane);27;44;0;43;1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;60;0;43;8,16;bash;/tmp\n"
    }
}
