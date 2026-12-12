import XCTest

/// The simulator's own check, for the start of a batch's shard: it leaves the simulator upright and fails, as the
/// simulator's fault rather than the app's, when the app can't be turned. A simulator left on its side, as by a
/// test stopped before its tear down, brings every later app up on its side, so the next tests' turns change
/// nothing; one that stopped turning fails every test that turns. Telling it to turn from Home does nothing, as
/// Home doesn't turn, so the app is launched and turned both ways while it can turn with the simulator.
final class SimulatorRotationGuardUITests: VoiceMuxUITestCase {
    @MainActor
    func testTheSimulatorTurnsTheAppBothWaysAndLeavesItUpright() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10), "no terminal")
        // Let an app brought up on its side finish turning, as it does a while after launch.
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(
            waitForWindow(wide: true),
            "INFRA: the simulator didn't rotate to landscape: \(app.windows.firstMatch.frame)"
        )
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(
            waitForWindow(wide: false),
            "INFRA: the simulator didn't rotate back upright: \(app.windows.firstMatch.frame)"
        )
    }

    /// Waits up to 5 s for the app's window to be wider than tall (`wide`) or not.
    @MainActor
    private func waitForWindow(wide: Bool) -> Bool {
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(5)
        while (window.frame.width > window.frame.height) != wide {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }
}
