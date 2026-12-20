import UIKit
import XCTest
@testable import VoiceMux

// The slide: the pane's surface moved up by whole rows above what covers its foot.
extension RedrawKeyboardAppTests {
    /// With the cursor on the pane's last row, the keyboard comes up over it: the surface slides up by whole rows,
    /// within a frame of the cover's change, until the cursor's row ends above the keyboard and its toolbar. The
    /// composer, a shorter cover, slides it too. None of it sends tmux a client size or changes the pane's text.
    /// The agent's bar has its own place above the toolbar, so at rest nothing slides.
    func testCursorStaysAboveTheKeyboard() {
        launch(redraw: "reprint_on_resize", scrollback: 100)
        guard let rows = Probe.rows() else { return XCTFail("no rows probe") }
        let resting = Probe.document()
        let cell = resting["cellHeight"] ?? 0
        XCTAssertGreaterThan(cell, 0, "the pane document probe has no row height")
        XCTAssertGreaterThan(resting["cursorBottom"] ?? -1, 0, "the pane's frame shows no cursor: \(resting)")
        XCTAssertNotNil(AXDriver.find("agent.dock"), "no agent bar")
        let restingCover = Self.coverTop()
        let cursor = Self.onScreen(resting, "cursorBottom")
        XCTAssertLessThan(restingCover - cursor, cell + 8, "the cursor isn't on the last row above the bar: \(resting)")
        XCTAssertEqual(resting["slide"] ?? -1, 0,
            "the pane slid with only the toolbar and the bar below it: \(resting)")
        XCTAssertEqual(RedrawKeyboardAppTests.lift(resting), resting["travel"] ?? 0, accuracy: 0.5,
                       "the pane's top rows are lifted out of view at rest: \(resting)")
        XCTAssertLessThanOrEqual(cursor, restingCover + 0.5,
            "the cursor's row ends under the toolbar or bar: \(resting)")

        let keyboardUp = unresizedStep("keyboard_up", rows: rows) { KeyboardAppProbe.show() }
        let keyboardTop = Double(KeyboardAppProbe.frame?.minY ?? 0)
        assertSlid("keyboard_up", keyboardUp, cell: cell, above: Self.coverTop(keyboardTop))
        assertMovedWithTheKeyboard("keyboard_up", keyboardUp.1, sign: 1)
        let keyboardDown = unresizedStep("keyboard_down", rows: rows) { KeyboardAppProbe.hide() }
        assertBack("keyboard_down", keyboardDown.0)
        assertMovedWithTheKeyboard("keyboard_down", keyboardDown.1, sign: -1)

        let composer = unresizedStep("composer_open", rows: rows) { ComposerAppSteps.open() }
        XCTAssertFalse(KeyboardAppProbe.isUp, "the composer brought the keyboard up")
        let fieldTop = Double(LayoutAppProbe.frame(ComposerAppSteps.field)?.minY ?? 0)
        assertSlid("composer_open", composer, cell: cell, above: Self.coverTop(fieldTop))
        XCTAssertFalse(composer.1.contains { $0.name == "pane.slideAnimated" }, "the composer's slide animated")
        assertBack("composer_close", unresizedStep("composer_close", rows: rows) { ComposerAppSteps.close() }.0)
    }

    /// The surface moved up by whole rows, no more than its cover's, and the cursor's row ends above `top`; the
    /// first slide came within a frame of the cover's change.
    private func assertSlid(_ name: String, _ result: (Document, [Probe.Event]), cell: Double, above top: Double) {
        let (document, events) = result
        let slide = document["slide"] ?? 0
        XCTAssertGreaterThan(slide, 0, "\(name): the pane didn't slide: \(document)")
        XCTAssertEqual(slide / cell, (slide / cell).rounded(), accuracy: 0.1, "\(name): not whole rows: \(document)")
        XCTAssertLessThan(slide, (document["cover"] ?? 0) + cell, "\(name): slid past the cover: \(document)")
        XCTAssertEqual(
            RedrawKeyboardAppTests.lift(document) - (document["travel"] ?? 0), slide, accuracy: 0.5,
            "\(name): the surface's origin didn't move by the slide: \(document)"
        )
        XCTAssertLessThanOrEqual(
            Self.onScreen(document, "cursorBottom"), top + 0.5,
                "\(name): the cursor's row ends under the cover: \(document)"
        )
        let slid = events.filter { $0.name == "pane.slid" }
        XCTAssertFalse(slid.isEmpty, "\(name): no pane.slid event")
        let late = Int(slid.first?["since_cover_ms"] ?? "") ?? .max
        XCTAssertLessThanOrEqual(late, 17, "\(name): the pane slid \(late) ms after the cover changed")
    }

    private func assertBack(_ name: String, _ document: Document) {
        XCTAssertEqual(document["slide"] ?? -1, 0, accuracy: 0.5, "\(name): the slide stayed: \(document)")
        XCTAssertEqual(RedrawKeyboardAppTests.lift(document) - (document["travel"] ?? 0), 0,
                       accuracy: 0.5, "\(name): the surface stayed lifted: \(document)")
    }

    /// The slide moved with the keyboard, on its curve, the way `sign` says (up: +1, down: -1).
    private func assertMovedWithTheKeyboard(_ name: String, _ events: [Probe.Event], sign: Int) {
        guard let moved = events.last(where: { $0.name == "pane.slideAnimated" }) else {
            return XCTFail("\(name): the slide didn't move with the keyboard: \(events.map(\.name))")
        }
        XCTAssertGreaterThan((Int(moved["distance"] ?? "") ?? 0) * sign, 0, "\(name): moved the wrong way: \(moved)")
        XCTAssertGreaterThan(Int(moved["duration_ms"] ?? "") ?? 0, 0, "\(name): \(moved)")
    }

    /// With the keyboard up, a full-screen program is shown from its top: no slide and no travel. It gets the rows
    /// above the keyboard's toolbar, the tall screen on or off: the one time the keyboard resizes tmux. With the tall
    /// screen off, the history place the user left comes back when it ends.
    func testAFullScreenProgramFitsAboveTheKeyboardTheOneTimeTheKeyboardResizesTmux() {
        for tall in ["1", "0"] {
            // The log events tap outlives each launch: read only this launch's events.
            let launchMark = Probe.mark()
            launch(redraw: "alternate_after=20,alternate_exit_after=30", scrollback: 200,
                   environment: ["VOICEMUX_TALL_SCREEN": tall])
            KeyboardAppProbe.show()
            AppHarness.spin(timeout: 1.5)
            var placeBefore: String?
            if tall == "0" {
                scrollUpIntoHistory(atLeast: 3, maxSwipes: 6)
                let rows = Probe.rows()
                XCTAssertLessThan(rows?.offset ?? 0, rows?.maxRow ?? 0, "tall=0: the drag didn't reach the history")
                placeBefore = rows?.rows.first
            }
            let deadline = Date().addingTimeInterval(30)
            AppHarness.spin(timeout: 30) { (Probe.rows()?.rows.first ?? "").contains("alternate") }
            XCTAssertTrue((Probe.rows()?.rows.first ?? "").contains("alternate row 1"),
                "tall=\(tall): no full-screen program")
            assertFittedAboveTheKeyboard(tall: tall, since: launchMark)
            guard let placeBefore else { continue }
            AppHarness.spin(timeout: max(1, deadline.timeIntervalSinceNow + 15)) {
                !(Probe.rows()?.rows.first ?? "alternate").contains("alternate")
            }
            AppHarness.spin(timeout: 1.5)
            let rows = Probe.rows()
            XCTAssertEqual(rows?.rows.first, placeBefore,
                "tall=\(tall): not back at the history place: \(String(describing: rows))")
            XCTAssertLessThan(rows?.offset ?? 0, rows?.maxRow ?? 0, "tall=\(tall): dropped to the bottom")
        }
    }

    private func assertFittedAboveTheKeyboard(tall: String, since launchMark: Int) {
        // Kept events after the launch's mark, without `events(since:)`'s drop check: the program's redraws may push
        // the launch's first events out of the tap's 150 while it waits, and only the newest matter here.
        var fitted: Probe.Event?
        AppHarness.spin(timeout: 10) {
            fitted = Probe.keptEvents().first {
                $0.number > launchMark && $0.name == "clientSize.policy" && $0["alt"] == "1" && $0["keyboard"] == "1"
            }
            return fitted != nil
        }
        XCTAssertNotNil(fitted, "tall=\(tall): no clientSize.policy with alt=1 keyboard=1 after this launch")
        guard let fitted, let altRows = fitted["rows"] else { return }
        _ = Probe.waitForEvent("pane.resized", since: fitted.number, timeout: 10) {
            $0["tmux_cells"]?.hasSuffix("x\(altRows)") == true
        }
        AppHarness.spin(timeout: 1)
        let shown = Probe.stillDocument()
        AppHarness.attachScreenshot("alternate_\(tall)", to: self)
        XCTAssertEqual(shown["slide"] ?? -1, 0, accuracy: 0.5, "tall=\(tall): the program slid: \(shown)")
        XCTAssertEqual(shown["travel"] ?? -1, 0, accuracy: 0.5, "tall=\(tall): the program traveled: \(shown)")
        XCTAssertEqual(RedrawKeyboardAppTests.lift(shown), 0, accuracy: 0.5,
                       "tall=\(tall): the program's first row isn't at the pane's top: \(shown)")
        let lastRow = Self.onScreen(shown, "contentBottom")
        let cover = Self.coverTop()
        XCTAssertLessThanOrEqual(lastRow, cover + 0.5,
            "tall=\(tall): the program's last row is under the toolbar: \(shown)")
        XCTAssertLessThan(cover - lastRow, (shown["cellHeight"] ?? 0) + 8,
            "tall=\(tall): a row more would fit: \(shown)")
    }

    /// Slow drags down the terminal, a second apart, until the pane is `rows` rows up or `maxSwipes` are spent.
    func scrollUpIntoHistory(atLeast rows: Int, maxSwipes: Int) {
        guard let frame = LayoutAppProbe.frame("terminal.screen") else { return XCTFail("no terminal screen") }
        for _ in 1...maxSwipes {
            TouchDriver.drag(
                from: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3),
                to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.7), steps: 30, stepDelay: 0.02
            )
            AppHarness.spin(timeout: 1)
            if (Probe.rows()?.rowsAboveBottom ?? 0) >= rows { return }
        }
    }
}
