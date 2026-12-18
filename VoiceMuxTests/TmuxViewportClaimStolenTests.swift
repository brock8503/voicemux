import XCTest

@testable import VoiceMux

/// Another client holding the window at its size, as a wide terminal on a Mac does: an answered claim or switch
/// waits a short time for its layout, then the next tap, key or switch tries again.
final class TmuxViewportClaimStolenTests: TmuxControllerTestCase {
    private static let wait: DispatchTimeInterval = .milliseconds(100)
    private static let desktopLayout = "d4fd,189x49,0,0,0"

    private static let onePaneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )
    private static let twoPaneWindow = windowRecord(
        id: 1, active: true, paneID: 1, layout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}",
        visibleLayout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}", name: "window-1"
    )

    private func shortenWait(_ controller: TmuxSessionController) async {
        controller.queue.async { controller.topologyWait = Self.wait }
        await drain(controller)
    }

    private func pastTheWait() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    /// The claim is answered, but the other client takes the size back before tmux's layout for it: a tap at once
    /// still waits, and a tap after the wait claims the size again.
    func testATapReclaimsTheSizeAfterAnotherClientTookItBack() async throws {
        let harness = try await readyController(listWindowsBody: Self.onePaneWindow, expectedPaneCount: 1)
        await shortenWait(harness.controller)
        var nextCommandNumber = harness.nextCommandNumber
        let desktop = "%layout-change @0 \(Self.desktopLayout) \(Self.desktopLayout) *\n"
        harness.controller.pump(Data(desktop.utf8))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.paneRecapture(0)])
        harness.controller.pump(Data(responseBlocks(count: 5, commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)

        harness.controller.claimActiveViewportIfNeeded()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"])
        harness.controller.pump(Data((responseBlock(commandNumber: &nextCommandNumber) + desktop).utf8))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()

        harness.controller.claimActiveViewportIfNeeded()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [], "a claim at once waits for the answered one's layout")

        try await pastTheWait()
        harness.controller.claimActiveViewportIfNeeded()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"], "the claim waited forever")
    }

    /// A pane switch tmux answered without a layout or pane change: the next switch waits, then goes out once the
    /// wait is over, without another update from tmux.
    func testASwitchGoesOutWhenTheAnsweredOneBroughtNoLayout() async throws {
        let harness = try await readyController(listWindowsBody: Self.twoPaneWindow, expectedPaneCount: 2)
        await shortenWait(harness.controller)
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-pane -Z -t %2\n"])
        harness.controller.pump(Data(responseBlock(commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)

        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [], "a switch at once waits for the answered one's layout")

        try await pastTheWait()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-pane -Z -t %2\n"], "the switch waited forever")
    }
}
