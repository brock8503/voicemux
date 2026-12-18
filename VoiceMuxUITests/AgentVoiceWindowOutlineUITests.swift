import XCTest

/// L199: an outline on the windows button (an approval in a window not on screen, or an action on the shown
/// window's tab) goes on the voice screen's own navigation button while the voice screen covers the terminal's,
/// never on the hidden one, whose chip used to show above the sheet.
final class AgentVoiceWindowOutlineUITests: AgentUITestCase {
    /// `window-0` with panes %0 and %1 on screen, and `3:logs` with pane %4 behind it.
    private static let windows =
        #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    func testAnApprovalInAnotherWindowMarksTheVoiceScreensButton() {
        launchWithAgentScript("close-other-window-approval", recordControl: true, tmuxWindows: Self.windows)
        startAgentDocked()
        let highlights = outlines(identifier: "agent.highlight")
        XCTAssertTrue(highlights.firstMatch.waitToExist(timeout: 8), "the windows button isn't outlined")
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitToExist(timeout: 5))

        expectOneOutline(highlights, on: "agent.voice.navigation", label: "needs approval")
    }

    /// Swiped up from the drawer, where the terminal's row shows the outline, to the voice screen: the outline
    /// moves to the voice screen's row with it, and is never on both.
    func testTheOutlineMovesToTheVoiceScreenAsTheDrawerIsSwipedUp() {
        launchWithAgentScript("close-other-window-approval", recordControl: true, tmuxWindows: Self.windows)
        openAgentDrawer()
        let highlights = outlines(identifier: "agent.highlight")
        XCTAssertTrue(highlights.firstMatch.waitToExist(timeout: 8), "the windows button isn't outlined")
        expectOneOutline(highlights, on: "terminal.navigation", label: "needs approval")

        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 6))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        XCTAssertTrue(app.otherElements["agent.voice"].waitToExist(timeout: 4), "the swipe didn't reach voice")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        expectOneOutline(highlights, on: "agent.voice.navigation", label: "needs approval")
    }

    /// new_window's tab is outlined on the voice screen's button too. Starting voice makes another window, which
    /// takes the screen and is outlined whole behind the sheet, so only tab-sized outlines count here.
    func testANewWindowsTabIsOutlinedOnTheVoiceScreen() {
        launchWithAgentScript(
            "activity-highlight", recordControl: true, highlightLingerMs: 30000, autoSend: "open a tests window",
            typeFreely: true, tmuxWindows: Self.windows
        )
        startAgentDocked()
        // The new window's tab, whatever its index: starting voice sends the script's text again, so the call
        // makes another window, whose tab the voice screen outlines.
        let tabs = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'agent.highlight.window.'"))
        XCTAssertTrue(tabs.firstMatch.waitToExist(timeout: 5), "calls: \(recordedControlCalls())")
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitToExist(timeout: 5))

        expectOneOutline(tabs, on: "agent.voice.navigation", label: nil, counting: { $0.frame.height < 100 })
    }

    private func outlines(identifier: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: identifier)
    }

    /// Exactly one outline that `counting` keeps, on `button`: the hidden row's never shows with it.
    private func expectOneOutline(
        _ outlines: XCUIElementQuery, on button: String, label: String?,
        counting: @escaping (XCUIElement) -> Bool = { _ in true },
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let target = app.buttons[button]
        XCTAssertTrue(target.waitToExist(timeout: 3), "\(button) isn't on screen", file: file, line: line)
        let counted = { outlines.allElementsBoundByIndex.filter(counting) }
        // The other row's outline goes as its row fades.
        let one = NSPredicate { _, _ in counted().count == 1 }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: one, object: nil)], timeout: 3), .completed,
            "\(outlines.count) outlines: \(outlines.allElementsBoundByIndex.map { $0.frame })", file: file, line: line
        )
        guard let outline = counted().first else { return }
        // The two rows' buttons sit about 20 pt apart, so the outline's middle must be in this one.
        XCTAssertTrue(
            target.frame.contains(CGPoint(x: outline.frame.midX, y: outline.frame.midY)),
            "the outline \(outline.frame) isn't on \(button) \(target.frame)", file: file, line: line
        )
        let sheet = app.otherElements["agent.voice"]
        if button.hasPrefix("agent.voice") {
            XCTAssertGreaterThanOrEqual(
                outline.frame.minY, sheet.frame.minY, "the outline is above the sheet", file: file, line: line
            )
        }
        if let label { XCTAssertEqual(outline.label, label, file: file, line: line) }
    }
}
