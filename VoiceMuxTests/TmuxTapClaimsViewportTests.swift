import XCTest

@testable import VoiceMux

/// A tap on the pane already in use (the screen asks tmux to select it again) claims the window whenever another
/// client has made it wider than the phone, every time and not only the first: tapping is how the phone takes the
/// size back.
final class TmuxTapClaimsViewportTests: TmuxControllerTestCase {
    private static let phoneLayout = "b7dd,83x44,0,0,0"
    private static let desktopLayout = "d4fd,189x49,0,0,0"
    private static let onePaneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: phoneLayout, visibleLayout: phoneLayout, name: "window-0"
    )

    func testEachTapOnTheActivePaneClaimsAWindowAnotherClientWidened() async throws {
        let harness = try await readyController(listWindowsBody: Self.onePaneWindow, expectedPaneCount: 1)
        var nextCommandNumber = harness.nextCommandNumber
        await widen(harness, &nextCommandNumber)

        harness.controller.requestSelectPane(paneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"], "the first tap didn't claim")

        // tmux answers and sizes the window for the phone; then the other client widens it again.
        harness.controller.pump(Data((
            responseBlock(commandNumber: &nextCommandNumber)
                + "%layout-change @0 \(Self.phoneLayout) \(Self.phoneLayout) *\n"
        ).utf8))
        await drain(harness.controller)
        await answerEverything(harness, &nextCommandNumber)
        await widen(harness, &nextCommandNumber)

        harness.controller.requestSelectPane(paneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"], "the second tap didn't claim")
    }

    /// The other client sizes the window to a desktop's, and the pane it resized is recaptured.
    private func widen(_ harness: ReadyControllerHarness, _ nextCommandNumber: inout Int) async {
        harness.controller.pump(Data(
            "%layout-change @0 \(Self.desktopLayout) \(Self.desktopLayout) *\n".utf8
        ))
        await drain(harness.controller)
        await answerEverything(harness, &nextCommandNumber)
    }

    /// Answers each command the controller has written since it was last read, as tmux would, with an empty reply.
    private func answerEverything(_ harness: ReadyControllerHarness, _ nextCommandNumber: inout Int) async {
        let commands = harness.recorder.takeStrings().joined()
            .split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        guard !commands.isEmpty else { return }
        harness.controller.pump(Data(responseBlocks(count: commands.count, commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)
    }
}
