import XCTest

/// The terminal's viewport around the composer and the keyboard, with the pane scrolled up: opening the composer,
/// the keyboard coming and going, typing, ↓, a drag to the end, a pane switch and a rotation, each followed by the
/// layout checker (`assertLayoutInvariants`). The simulated server has two panes, 600 lines of history and a
/// spinner redrawing 12 times a second, and follows the client's size, so a resize would show in the log.
///
/// The viewport's move count (`unheld=` on `terminal.pane.rows`) is checked around app-driven steps only: never
/// across the swipe that scrolls the pane up, a drag, or a pane switch.
///
/// On `VoiceMuxAppUITests` for its keyboard and pane helpers.
@MainActor
extension VoiceMuxAppUITests {
    /// A rotation with the composer and keyboard up while scrolled up, and back: the pane stays scrolled up and the
    /// composer sits on the keyboard each way (the rotation may resize the pane). Then a switch to the other pane
    /// with the composer open: the composer stays, and the new pane, at its bottom, shows its cursor above it.
    func testRotatingAndSwitchingPanesWithTheComposerOpen() throws {
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchScrolledUpPanes()
        openTerminalComposer()
        focusComposer(.terminal)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            let mark = layoutMark()
            XCUIDevice.shared.orientation = orientation
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            assertLayoutInvariants(
                .terminal, after: "rotated_\(name)_scrolled_up", since: mark,
                expect: LayoutExpectations(
                    composerOpen: true, keyboardUp: true, terminalAtBottom: false, allowedViewportMoves: nil,
                    forbidsTmuxResize: false
                )
            )
        }

        let mark = layoutMark()
        let before = try readRows()
        goToPane(at: 1)
        let switched = try waitForRows { $0.isAtBottom && $0 != before }
        XCTAssertTrue(switched.isAtBottom, "the other pane didn't show at its bottom: \(switched)")
        assertLayoutInvariants(
            .terminal, after: "pane_switch_composer_open", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: true, allowedViewportMoves: nil
            )
        )
    }

    // MARK: Helpers

    /// The two-pane spinner session, keyboard down, pane 0 scrolled up so ↓ shows; returns ↓.
    ///
    /// The two panes sit side by side, pane 0 on the left (192 pt of the 402 pt screen on an iPhone 17 Pro), so a
    /// swipe at the screen's middle lands on the split and never moves pane 0 (sets=0). Up to three press-drags
    /// run down the middle of pane 0, from 30% to 80% of the screen's height, until the pane leaves its bottom.
    @discardableResult
    private func launchScrolledUpPanes(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        launchSimulatedTerminalForLayout(scrollback: 600, redraw: "spinner_fps=12", panes: [0, 1])
        return scrollPaneUp(file: file, line: line)
    }

    /// Scrolls the focused pane up from its bottom with press-drags and waits for ↓; returns ↓.
    @discardableResult
    private func scrollPaneUp(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let screen = app.otherElements["terminal.screen"].firstMatch.frame
        let x = focusedPaneMidX()
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: x, dy: screen.minY + screen.height * 0.3))
        let end = origin.withOffset(CGVector(dx: x, dy: screen.minY + screen.height * 0.8))
        for _ in 0..<3 {
            start.press(forDuration: 0.05, thenDragTo: end)
            if (try? waitForRows { !$0.isAtBottom })?.isAtBottom == false { break }
        }
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitToExist(timeout: 5), "scrolling up did not show ↓", file: file, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let rows = try? readRows()
        XCTAssertFalse(rows?.isAtBottom ?? true, "the drags didn't scroll the pane up: \(String(describing: rows))",
                       file: file, line: line)
        return button
    }

    /// The middle of the focused pane across the screen, from `terminal.pane.document`'s `surfaceX` and `width`
    /// (pane 0 is the left one when two sit side by side); the screen's middle if the probe can't be read.
    private func focusedPaneMidX() -> CGFloat {
        let text = app.descendants(matching: .any)["terminal.pane.document"].firstMatch.value as? String ?? ""
        let screen = app.otherElements["terminal.screen"].firstMatch.frame
        guard let document = PaneDocumentProbe(text), let width = document["width"] else { return screen.midX }
        return screen.minX + CGFloat(document["surfaceX"] ?? 0) + CGFloat(width) / 2
    }

    private func readRows(file: StaticString = #filePath, line: UInt = #line) throws -> PaneRowsProbe {
        let probe = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        let text = probe.value as? String ?? ""
        return try XCTUnwrap(PaneRowsProbe(text), "unreadable terminal.pane.rows: \(text)", file: file, line: line)
    }

    /// The rows probe once `condition` holds, or as it is after 5 s.
    private func waitForRows(_ condition: (PaneRowsProbe) -> Bool) throws -> PaneRowsProbe {
        let deadline = Date().addingTimeInterval(5)
        var rows = try readRows()
        while !condition(rows), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            rows = try readRows()
        }
        return rows
    }
}
