import XCTest

/// Turning the phone in the redraw tests, which read what a turn does to the pane: the app has to turn with it.
/// A simulator left on its side, or one that holds a turn, changes nothing when told to turn to where it already
/// thinks it is, so the pane never resized and the tests failed waiting for events that could not come
/// ("no redraw.settled", "the render hold didn't time out: []").
extension RedrawSmoothnessUITests {
    /// Launches the seeded terminal, telling the phone to stand upright first.
    @MainActor
    func launchUpright() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
    }

    /// Waits `seconds` for the launch to settle, with the app upright. Home doesn't turn, so a simulator left on its
    /// side (by a test stopped before its tear down) brings the app up on its side a while after launch, whatever it
    /// was told before; such an app is turned away and back, and settles again, so a turn to landscape resizes it.
    @MainActor
    func settleUpright(for seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        guard waitForWindow(wide: true, timeout: 0) else { return }
        print("REDRAW the app came up on its side; standing it up")
        signalAgain(.portrait)
        XCTAssertTrue(
            waitForWindow(wide: false, timeout: 5),
            "the simulator didn't rotate: the app launched on its side and stayed there, window "
                + "\(app.windows.firstMatch.frame)"
        )
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Turns the phone to `orientation` and waits for the app's window to turn with it. A simulator that holds the
    /// turn is told again, from the other side; one that still doesn't turn fails here, saying so.
    @MainActor
    func turn(to orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
        let wide = orientation.isLandscape
        XCTAssertFalse(
            waitForWindow(wide: wide, timeout: 0),
            "the simulator didn't rotate: the app was already \(wide ? "on its side" : "upright") before the turn",
            file: file, line: line
        )
        XCUIDevice.shared.orientation = orientation
        guard !waitForWindow(wide: wide, timeout: 5) else { return }
        print("REDRAW turn to \(orientation.rawValue) held by the simulator; signalling it again")
        signalAgain(orientation)
        XCTAssertTrue(
            waitForWindow(wide: wide, timeout: 5),
            "the simulator didn't rotate: the app stayed \(wide ? "upright" : "on its side") after two turns to "
                + "\(wide ? "landscape" : "portrait"), window \(app.windows.firstMatch.frame)",
            file: file, line: line
        )
    }

    /// The log events after `mark`, once a `name` event is among them.
    @MainActor
    func readEvents(after name: String, since mark: Int, timeout: TimeInterval = 10) throws -> [Event] {
        _ = try waitForEvent(name, since: mark, timeout: timeout)
        return try readEvents(since: mark)
    }

    /// Tells the simulator to turn to `orientation` from the other side, as one already there ignores it.
    @MainActor
    private func signalAgain(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation.isLandscape ? .portrait : .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCUIDevice.shared.orientation = orientation
    }

    /// Waits for the app's window to be wider than tall (`wide`) or not.
    @MainActor
    private func waitForWindow(wide: Bool, timeout: TimeInterval) -> Bool {
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while (window.frame.width > window.frame.height) != wide {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }
}
