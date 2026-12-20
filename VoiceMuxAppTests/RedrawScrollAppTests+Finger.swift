import UIKit
import XCTest
@testable import VoiceMux

// A finger's rest in the busy pane: where a slow drag is let go, and where output waits while it holds.
extension RedrawScrollAppTests {
    /// With the keyboard up the pane slides its rows above it, and a small, slow scroll up into the rows the slide
    /// lifted stays where it is let go while a spinner redraws the cursor's row; ↓, or typing, brings it back to the
    /// slid bottom. The tall screen on and off.
    func testASmallScrollUpWithTheKeyboardUpStaysWhileASpinnerDraws() {
        for tall in ["1", "0"] {
            launch(redraw: "spinner_fps=12", scrollback: 100, environment: ["VOICEMUX_TALL_SCREEN": tall])
            KeyboardAppProbe.show()
            AppHarness.spin(timeout: 1.5)
            let slid = Probe.document()
            let cell = slid["cellHeight"] ?? 0
            let slidBottom = slid["offsetY"] ?? -1
            XCTAssertGreaterThan(slid["slide"] ?? 0, 3 * cell,
                "tall=\(tall): the pane didn't slide above the keyboard: \(slid)")
            XCTAssertNil(AXDriver.find("terminal.scrollToBottom"), "tall=\(tall): a ↓ button at the slid bottom")
            for rows in [2.0, 3.0] {
                assertSmallScrollRests(tall: tall, rows: rows, cell: cell, slidBottom: slidBottom)
            }
        }
    }

    private func assertSmallScrollRests(tall: String, rows: Double, cell: Double, slidBottom: Double) {
        guard let frame = LayoutAppProbe.frame("terminal.screen") else { return XCTFail("no terminal screen") }
        let name = "tall=\(tall) \(Int(rows)) rows"
        // Slowly, held at the end so nothing flings.
        let start = CGPoint(x: frame.minX + frame.width * 0.25, y: frame.minY + frame.height * 0.15)
        FingerAppDriver.drag(from: start, to: CGPoint(x: start.x, y: start.y + CGFloat(rows * cell)), press: 0.2,
                             duration: 0.6, hold: 0.4)
        // XCUITest reads once the app is idle: the lift's rest has been taken by then.
        AppHarness.spin(timeout: 0.6)
        let rested = Probe.document()
        let offsetY = rested["offsetY"] ?? -1
        XCTAssertLessThan(offsetY, slidBottom - cell / 2, "\(name): the scroll went back to the slid bottom: \(rested)")
        XCTAssertEqual((slidBottom - offsetY) / cell, ((slidBottom - offsetY) / cell).rounded(), accuracy: 0.05,
                       "\(name): not a whole row up from the slid bottom: \(rested)")
        XCTAssertEqual(rested["slideRest"] ?? -1, slidBottom - offsetY, accuracy: 0.5,
                       "\(name): the pane didn't keep the rest in the slide: \(rested)")
        XCTAssertNotNil(AXDriver.waitFor("terminal.scrollToBottom", timeout: 2), "\(name): no ↓ button")
        // The spinner redraws the cursor's row about 24 times meanwhile.
        AppHarness.spin(timeout: 2)
        let held = Probe.document()
        XCTAssertEqual(held["offsetY"] ?? -1, offsetY, accuracy: 0.5, "\(name): output moved the rest: \(held)")
        XCTAssertEqual(held["slideRest"] ?? -1, rested["slideRest"] ?? -2, accuracy: 0.5, "\(name): \(held)")

        let how = rows == 2 ? "↓" : "typing"
        if rows == 2 {
            TouchDriver.tap("terminal.scrollToBottom")
        } else {
            KeyboardAppProbe.assertOwned(by: "terminal", input: "terminal.screen")?.insertText("x")
        }
        AppHarness.spin(timeout: 1)
        let back = Probe.document()
        XCTAssertEqual(back["offsetY"] ?? -1, slidBottom, accuracy: 0.5, "\(name): \(how) didn't go back: \(back)")
        XCTAssertEqual(back["slideRest"] ?? 0, -1, "\(name): \(how) left the rest in the slide: \(back)")
        XCTAssertNil(AXDriver.find("terminal.scrollToBottom"), "\(name): the ↓ button stayed after \(how)")
    }

    /// Output that arrives while a finger holds the pane at its bottom waits below the finger: on the short screen
    /// with the keyboard up, the line under the finger stays, and after the lift the view stays, with the count of
    /// the lines that came.
    func testOutputDuringADragAtTheBottomWaitsBelowTheFinger() {
        assertOutputDuringADragWaitsBelowTheFinger(tall: "0", keyboard: true)
    }

    /// The same in the tall grid, the keyboard down.
    func testOutputDuringADragInTheTallGridWaitsBelowTheFinger() {
        assertOutputDuringADragWaitsBelowTheFinger(tall: "1", keyboard: false)
    }

    /// A finger takes the pane at its bottom, three rows down, and holds it there for 3 s while 8 lines a second come.
    private func assertOutputDuringADragWaitsBelowTheFinger(tall: String, keyboard: Bool) {
        launch(redraw: "appends=8", scrollback: 400,
               environment: ["VOICEMUX_TALL_SCREEN": tall, "VOICEMUX_UI_TEST_NEW_ROWS": "1"])
        if keyboard { KeyboardAppProbe.show() }
        AppHarness.spin(timeout: 1.5)
        let cell = Probe.document()["cellHeight"] ?? 0
        guard cell > 0, let start = Probe.rows(), let frame = LayoutAppProbe.frame("terminal.screen") else {
            return XCTFail("no row height, rows or screen")
        }
        XCTAssertEqual(start.rowsAboveBottom, 0, "the pane didn't start at its bottom: \(start)")
        guard let before = Self.windowTopLine(start, Probe.document(), cell: cell) else {
            return XCTFail("no line on top: \(start)")
        }
        let from = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        var held: (Probe.Rows, Document)?
        FingerAppDriver.drag(from: from, to: CGPoint(x: from.x, y: from.y + 3 * cell), press: 0.02, duration: 0.3,
                             hold: 3) { held = Probe.rows().map { ($0, Probe.document()) } }
        guard let (rows, document) = held, let after = Self.windowTopLine(rows, document, cell: cell) else {
            return XCTFail("no read while the finger held the pane")
        }
        XCTAssertLessThanOrEqual(after - before, 6,
            "the output moved the lines under the finger: \(before) to \(after) \(rows)")
        XCTAssertGreaterThanOrEqual(after - before, -6, "the drag went further than three rows: \(before) to \(after)")
        XCTAssertNotNil(AXDriver.waitFor("terminal.scrollToBottom", timeout: 2),
            "the view left off the bottom has no button")
        guard let rested = restingTopLine(cell: cell) else { return XCTFail("the view never came to rest") }
        AppHarness.spin(timeout: 1.5)
        let later = Probe.rows().flatMap { Self.windowTopLine($0, Probe.document(), cell: cell) }
        XCTAssertEqual(later, rested, "the output moved the view after the finger lifted")
        XCTAssertGreaterThanOrEqual(newLines(), 20, "the lines that came below aren't counted")
    }

    /// The number of the line at the window's top: the viewport's top line and the rows the surface is moved up past
    /// the window's top (the tall grid's travel or the slide's lift); nil when no top row is a line.
    static func windowTopLine(_ rows: Probe.Rows, _ document: Document, cell: Double) -> Int? {
        guard let (index, line) = rows.rows.enumerated().lazy.compactMap({ index, row in
            lineNumber(row).map { (index, $0) }
        }).first else { return nil }
        let lift = RedrawKeyboardAppTests.lift(document)
        return line - index + Int((lift / cell).rounded())
    }

    /// The window's top line once it has held for three reads 0.3 s apart, within 6 s.
    private func restingTopLine(cell: Double) -> Int? {
        var last: Int?
        var same = 0
        let rested = AppHarness.spin(timeout: 6) {
            let line = Probe.rows().flatMap { Self.windowTopLine($0, Probe.document(), cell: cell) }
            same = line != nil && line == last ? same + 1 : 0
            last = line
            if same >= 2 { return true }
            AppHarness.spin(timeout: 0.3)
            return false
        }
        return rested ? last : nil
    }
}
