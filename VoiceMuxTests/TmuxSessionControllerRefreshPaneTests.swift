import Foundation
import XCTest

@testable import VoiceMux

/// A pane tmux changed without `%output` (the "Pane is dead" line, a respawn's reset screen) is read from tmux again.
final class TmuxSessionControllerRefreshPaneTests: TmuxControllerTestCase {
    private static let oneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", name: "shell"
    )

    func testARefreshRecapturesThePane() async throws {
        let harness = try await readyController(listWindowsBody: Self.oneWindow, expectedPaneCount: 1)

        harness.controller.requestRefreshPane(TmuxPaneID(0))
        await drain(harness.controller)

        XCTAssertEqual(harness.recorder.takeStrings(), [Self.paneRecapture(0)])
    }

    func testAPaneTheClientDoesNotKnowSendsNothing() async throws {
        let harness = try await readyController(listWindowsBody: Self.oneWindow, expectedPaneCount: 1)

        harness.controller.requestRefreshPane(TmuxPaneID(9))
        await drain(harness.controller)

        XCTAssertEqual(harness.recorder.takeStrings(), [])
    }
}
