import XCTest

@testable import VoiceMux

/// Another client keeps the window wider than the phone and takes the size back before tmux's layout for the
/// phone's claim comes. Each way the phone claims (a tap on the pane in use, a key, a return to the app) waits for
/// that layout a short time, then claims the size again.
final class TmuxClaimRetryPathsTests: TmuxControllerTestCase {
    /// Long enough that the claim at once is well inside it on a slow host.
    private static let wait: DispatchTimeInterval = .milliseconds(500)
    private static let phoneLayout = "b7dd,83x44,0,0,0"
    private static let desktopLayout = "d4fd,189x49,0,0,0"
    private static let onePaneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: phoneLayout, visibleLayout: phoneLayout, name: "window-0"
    )

    func testATapClaimsAgainAfterTheLayoutWasMissed() async throws {
        try await assertClaimsAgainAfterTheLayoutWasMissed { $0.requestSelectPane(paneID: 0) }
    }

    func testAKeyClaimsAgainAfterTheLayoutWasMissed() async throws {
        try await assertClaimsAgainAfterTheLayoutWasMissed { XCTAssertTrue($0.sendInput(paneID: 0, Data("a".utf8))) }
    }

    func testReturningToTheAppClaimsAgainAfterTheLayoutWasMissed() async throws {
        try await assertClaimsAgainAfterTheLayoutWasMissed { $0.reclaimActiveViewport() }
    }

    private func assertClaimsAgainAfterTheLayoutWasMissed(
        _ claim: (TmuxSessionController) -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let harness = try await readyController(listWindowsBody: Self.onePaneWindow, expectedPaneCount: 1)
        let controller = harness.controller
        controller.queue.async { controller.topologyWait = Self.wait }
        var nextCommandNumber = harness.nextCommandNumber
        await widen(harness, &nextCommandNumber)

        claim(controller)
        await drain(controller)
        let first = await claimed(harness, &nextCommandNumber)
        XCTAssertTrue(first, "the first claim didn't go", file: file, line: line)
        // tmux answers, but the other client takes the size back before any layout at the phone's size.
        await widen(harness, &nextCommandNumber)

        claim(controller)
        await drain(controller)
        let atOnce = await claimed(harness, &nextCommandNumber)
        XCTAssertFalse(atOnce, "a claim at once waits for the layout", file: file, line: line)

        // Past the wait the claim goes again; it is tried until it does, for at most 3 s.
        let deadline = ContinuousClock.now + .seconds(3)
        var pastTheWait = false
        while !pastTheWait, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            claim(controller)
            await drain(controller)
            pastTheWait = await claimed(harness, &nextCommandNumber)
        }
        XCTAssertTrue(pastTheWait, "the claim waited forever for the layout", file: file, line: line)
    }

    /// Whether the controller asked tmux for the window since it was last read; answers all it wrote.
    private func claimed(_ harness: ReadyControllerHarness, _ nextCommandNumber: inout Int) async -> Bool {
        let commands = await answerEverything(harness, &nextCommandNumber)
        return commands.contains("select-window")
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
