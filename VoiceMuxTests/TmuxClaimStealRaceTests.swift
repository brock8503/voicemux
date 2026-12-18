import XCTest

@testable import VoiceMux

/// tmux 3.8 with its default window-size (latest), a Mac terminal attached at a desktop's size: the phone's claim is
/// answered and tmux sends the window at the phone's size, then the Mac's next key takes it back and tmux sends the
/// desktop's size again (a scratch -L server's control stream, 2026-12-18). The claim got its layout, so the next
/// tap claims at once rather than waiting out `topologyWait`.
final class TmuxClaimStealRaceTests: TmuxControllerTestCase {
    /// Long enough that "at once" is well inside it on a slow host.
    private static let wait: DispatchTimeInterval = .seconds(5)
    private static let phoneLayout = "b7dd,83x44,0,0,0"
    private static let desktopLayout = "d4fd,189x49,0,0,0"
    private static let onePaneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: phoneLayout, visibleLayout: phoneLayout, name: "window-0"
    )

    private static func layoutChange(_ layout: String) -> String {
        "%layout-change @0 \(layout) \(layout) *\n"
    }

    func testATapClaimsAtOnceWhenTheClaimsLayoutCameAndWasTakenBackInOneChunk() async throws {
        try await assertATapClaimsAtOnce(sameChunk: true)
    }

    func testATapClaimsAtOnceWhenTheClaimsLayoutCameAndWasTakenBackLater() async throws {
        try await assertATapClaimsAtOnce(sameChunk: false)
    }

    private func assertATapClaimsAtOnce(
        sameChunk: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let harness = try await readyController(listWindowsBody: Self.onePaneWindow, expectedPaneCount: 1)
        let controller = harness.controller
        controller.queue.async { controller.topologyWait = Self.wait }
        var nextCommandNumber = harness.nextCommandNumber
        controller.pump(Data(Self.layoutChange(Self.desktopLayout).utf8))
        await drain(controller)
        await answerEverything(harness, &nextCommandNumber)

        controller.requestSelectPane(paneID: 0)
        await drain(controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"], "the first tap didn't claim",
                       file: file, line: line)
        let answer = responseBlock(commandNumber: &nextCommandNumber)
        let claimed = Self.layoutChange(Self.phoneLayout)
        let takenBack = Self.layoutChange(Self.desktopLayout)
        if sameChunk {
            controller.pump(Data((answer + claimed + takenBack).utf8))
            await drain(controller)
        } else {
            controller.pump(Data((answer + claimed).utf8))
            await drain(controller)
            await answerEverything(harness, &nextCommandNumber)
            controller.pump(Data(takenBack.utf8))
            await drain(controller)
        }
        await answerEverything(harness, &nextCommandNumber)

        controller.requestSelectPane(paneID: 0)
        await drain(controller)
        let commands = await answerEverything(harness, &nextCommandNumber)
        XCTAssertTrue(commands.contains("select-window"),
                      "the claim's layout came, but the next tap waited for it (sent \(commands))",
                      file: file, line: line)
    }

    /// Answers each command the controller has written since it was last read, as tmux would, with an empty reply.
    @discardableResult
    private func answerEverything(_ harness: ReadyControllerHarness, _ nextCommandNumber: inout Int) async -> [String] {
        let commands = harness.recorder.takeStrings().joined()
            .split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        guard !commands.isEmpty else { return [] }
        harness.controller.pump(Data(responseBlocks(count: commands.count, commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)
        return commands
    }
}
