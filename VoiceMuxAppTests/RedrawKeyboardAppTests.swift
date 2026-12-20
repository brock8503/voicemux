import UIKit
import XCTest
@testable import VoiceMux

/// The busy pane under the keyboard, the composer and the agent's bar (was RedrawSmoothnessUITests' tests of the
/// same): they cover the terminal's foot and slide the pane by whole rows rather than resize tmux, a drag to the end
/// with the composer up reaches the slid bottom, and a full-screen program is fitted above the keyboard. On the
/// simulated tmux, in process, read through `RedrawAppProbe`.
@MainActor
final class RedrawKeyboardAppTests: XCTestCase {
    typealias Probe = RedrawAppProbe
    typealias Document = [String: Double]

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    /// The keyboard, the composer and the agent's bar never send tmux a client size: the simulated Ink never
    /// reprints and the pane's text stays as it was. The launch sends at most the tall rows, once.
    func testKeyboardAndComposerNeverResizeTmux() {
        // The log events tap lives as long as the process: the launch's events are those after this mark.
        let launchMark = Probe.mark()
        launch(redraw: "reprint_on_resize", scrollback: 100, environment: [
            "VOICEMUX_UI_TEST_AGENT_SCRIPT": "live-on-start", "VOICEMUX_UI_TEST_DOCKED_LAUNCH": "1"
        ])
        let launched = Probe.events(since: launchMark)
        let sizes = launched.filter { $0.name == "clientSize.sent" }
        guard let policy = launched.last(where: { $0.name == "clientSize.policy" }), let tall = policy["rows"],
              let shown = policy["visible_rows"] else {
            return XCTFail("no client size policy with rows and shown rows was logged")
        }
        // The attach goes at the rows shown, once the screen has laid out, so the launch sends tmux at most one
        // client size: the tall rows, once, if they differ (`events(since:)` fails if the tap dropped any).
        XCTAssertEqual(sizes.map { $0["rows"] ?? "?" }, shown == tall ? [] : [tall],
                       "the launch didn't send only the tall rows: \(sizes.map(\.fields))")
        XCTAssertEqual(Set(sizes.map { $0["cols"] ?? "?" }), [policy["cols"] ?? "-"], "the launch's columns vary")
        guard let rows = Probe.rows() else { return XCTFail("no rows probe") }
        let step = { (name: String, action: () -> Void) in _ = self.unresizedStep(name, rows: rows, action) }
        step("keyboard_up") { KeyboardAppProbe.show() }
        step("keyboard_down") { KeyboardAppProbe.hide() }
        step("composer_open") { ComposerAppSteps.open() }
        step("composer_two_lines") {
            ComposerAppSteps.focus()
            ComposerAppSteps.type("first line\nsecond line")
            XCTAssertEqual(ComposerAppSteps.text, "first line\nsecond line")
        }
        step("composer_close") { ComposerAppSteps.close() }
        agentBarSteps(step)
    }

    /// The agent's bar going live, hidden under the voice screen, and back.
    private func agentBarSteps(_ step: (String, () -> Void) -> Void) {
        XCTAssertNotNil(AXDriver.waitForSettled("agent.dock", timeout: 5), "no agent bar")
        step("dock_live") {
            TouchDriver.tap("agent.dock")
            XCTAssertTrue(AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 5),
                "the conversation didn't start")
        }
        step("dock_hidden") {
            TouchDriver.tap("agent.dock.voice")
            XCTAssertNotNil(AXDriver.waitForSettled("agent.voice", timeout: 5), "no voice screen")
            XCTAssertTrue(AXDriver.waitForAbsence("agent.dock", timeout: 5),
                "the agent's bar stayed under the voice screen")
        }
        step("dock_shown") {
            // The voice screen's pan doesn't always take the first synthesized drag in process: drag again, up to
            // three times. A swipe that never shows the drawer fails, as in the UI test.
            for _ in 0..<3 where AXDriver.find("agent.voice") != nil {
                dragSheetDown("agent.voice", toY: 0.6)
                if AXDriver.waitForSettled("agent.drawer", timeout: 3) != nil { break }
            }
            guard AXDriver.find("agent.drawer") != nil else {
                return XCTFail("swiping the voice screen down showed no drawer")
            }
            dragSheetDown("agent.drawer", toY: 0.98)
            XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 4), "swiping the drawer down kept it")
            XCTAssertNotNil(AXDriver.waitFor("agent.dock", timeout: 5), "the agent's bar didn't come back")
        }
    }

    /// With the composer and the keyboard up, flinging the pane all the way down its history reaches its bottom row,
    /// slid: the cursor's row ends above the composer, ↓ goes, and nothing drops the pane back a row.
    func testDraggingToTheEndWithTheComposerUpReachesTheSlidBottom() {
        launch(redraw: "reprint_on_resize", scrollback: 143, environment: ["VOICEMUX_TALL_SCREEN": "0"])
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        AppHarness.spin(timeout: 1)
        guard let start = Probe.rows() else { return XCTFail("no rows probe") }
        XCTAssertEqual(start.rowsAboveBottom, 0, "the pane didn't start at its bottom: \(start)")
        assertTodaysDocument(Probe.document(), atBottom: true, "at the start")
        for _ in 0..<4 {
            fling(from: 0.15, to: 0.45)
            if (Probe.rows()?.rowsAboveBottom ?? 0) >= start.length { break }
        }
        XCTAssertGreaterThan(Probe.rows()?.rowsAboveBottom ?? 0, 0, "the flings didn't scroll the pane up")
        assertTodaysDocument(Probe.document(), atBottom: false, "scrolled up")
        XCTAssertNotNil(AXDriver.waitFor("terminal.scrollToBottom", timeout: 3), "no ↓ button while scrolled up")
        var last = (Probe.rows()?.offset, Probe.document()["offsetY"] ?? 0)
        for _ in 0..<10 {
            fling(from: 0.4, to: 0.1)
            let now = (Probe.rows()?.offset, Probe.document()["offsetY"] ?? 0)
            if now.0 == last.0, abs(now.1 - last.1) < 0.5 { break }
            last = now
        }
        let samples = (0..<6).compactMap { _ -> (Probe.Rows, Document)? in
            AppHarness.spin(timeout: 0.25)
            return Probe.rows().map { ($0, Probe.document()) }
        }
        guard let (rows, document) = samples.last else { return XCTFail("no samples") }
        AppHarness.attachScreenshot("dragged_to_end", to: self)
        assertAtTheSlidBottom(rows, document, samples: samples)
    }

    private func assertAtTheSlidBottom(_ rows: Probe.Rows, _ document: Document, samples: [(Probe.Rows, Document)]) {
        XCTAssertEqual(rows.offset, rows.maxRow, "the flings stopped short of the bottom row: \(rows)")
        XCTAssertNil(AXDriver.find("terminal.scrollToBottom"), "the ↓ button stayed at the bottom: \(rows)")
        XCTAssertGreaterThan(document["slide"] ?? 0, 0, "the pane didn't slide above the composer: \(document)")
        let fieldTop = LayoutAppProbe.frame(ComposerAppSteps.field)?.minY ?? 0
        XCTAssertLessThanOrEqual(
            Self.onScreen(document, "cursorBottom") + (document["cellHeight"] ?? 0), Double(fieldTop) + 0.5,
            "the cursor's row and the one under it don't end above the composer: \(document)"
        )
        for (sampleRows, sampleDocument) in samples {
            XCTAssertEqual(sampleRows.offset, sampleRows.maxRow, "the pane dropped back off its bottom: \(sampleRows)")
            assertTodaysDocument(sampleDocument, atBottom: true, "at the end")
        }
    }

    /// A second client wider than the phone: the pane is fitted to the screen's width, and with the keyboard up its
    /// cursor's row still sits above the toolbar.
    func testAWiderSecondClientsPaneIsFittedAndItsCursorStaysAboveTheKeyboard() {
        // The log events tap outlives each test: read only this launch's events.
        let launchMark = Probe.mark()
        launch(redraw: "wide_client_after=2,reprint_on_resize", scrollback: 100)
        let scaled = Probe.waitForEvent("pane.scaled", since: launchMark, timeout: 25)
        XCTAssertLessThan(Double(scaled?["scale"] ?? "1") ?? 1, 1,
            "the pane wasn't scaled: \(String(describing: scaled))")
        AppHarness.spin(timeout: 1)
        let fitted = Probe.document()
        XCTAssertLessThan(fitted["fit"] ?? 1, 1, "\(fitted)")
        XCTAssertLessThanOrEqual(
            fitted["screenWidth"] ?? .infinity, Double(AppHarness.root?.bounds.width ?? 0) + 1,
            "the pane runs past the screen's right edge: \(fitted)"
        )
        KeyboardAppProbe.show()
        AppHarness.spin(timeout: 2)
        let raised = Probe.document()
        let toolbarTop = LayoutAppProbe.frame("terminal.toolbar-key.0")?.minY ?? 0
        XCTAssertGreaterThan(raised["cursorScreenBottom"] ?? -1, 0, "the fitted pane shows no cursor: \(raised)")
        XCTAssertLessThanOrEqual(
            raised["cursorScreenBottom"] ?? .infinity, Double(toolbarTop) + 0.5,
            "the fitted pane's cursor is under the keyboard's toolbar: \(raised)"
        )
    }

    // MARK: Helpers

    /// `RedrawSmoothnessUITests.launch`: the keyboard down, the pane filled.
    func launch(redraw: String, scrollback: Int, environment: [String: String] = [:], settle: TimeInterval = 4) {
        var all = environment
        if scrollback > 0 { all["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)" }
        Probe.launch(redraw: redraw, panes: [0], environment: all, settle: settle)
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 5)
    }

    /// A step that must send tmux no size, resize no pane and leave the pane's text and history as `rows`.
    func unresizedStep(_ name: String, rows: Probe.Rows, _ action: () -> Void) -> (Document, [Probe.Event]) {
        let mark = Probe.mark()
        action()
        AppHarness.spin(timeout: 2)
        let events = Probe.events(since: mark)
        let document = Probe.document()
        XCTAssertEqual(events.filter { $0.name == "clientSize.sent" }.count, 0, "\(name) sent tmux a client size")
        XCTAssertEqual(events.filter { $0.name == "pane.resized" }.count, 0, "\(name) resized the pane")
        let after = Probe.rows()
        XCTAssertEqual(after?.rows, rows.rows,
            "\(name) changed the pane's text: \(String(describing: after)), before \(rows)")
        XCTAssertEqual(after?.maxRow, rows.maxRow, "\(name) changed the pane's history")
        return (document, events)
    }

    /// A fast fling in the pane, left of the middle, from `from` to `to` (fractions of the terminal's height).
    func fling(from start: CGFloat, to end: CGFloat) {
        guard let frame = LayoutAppProbe.frame("terminal.screen") else { return }
        let paneX = frame.minX + frame.width * 0.25
        FingerAppDriver.fling(
            from: CGPoint(x: paneX, y: frame.minY + frame.height * start),
            to: CGPoint(x: paneX, y: frame.minY + frame.height * end)
        )
        AppHarness.spin(timeout: 1.5)
    }

    /// With the tall screen off the pane's document is as before the tall grid; at the bottom the surface is up by
    /// the slide alone.
    func assertTodaysDocument(_ document: Document, atBottom: Bool, _ context: String, line: UInt = #line) {
        XCTAssertEqual(document["window"] ?? -1, document["height"] ?? -2, accuracy: 0.05,
                       "\(context): the window isn't the pane: \(document)", line: line)
        XCTAssertEqual(document["travel"] ?? -1, 0, "\(context): the surface travels: \(document)", line: line)
        XCTAssertEqual(document["gridRest"] ?? 0, -1,
            "\(context): a rest in the grid's region: \(document)", line: line)
        guard atBottom else { return }
        XCTAssertEqual(RedrawKeyboardAppTests.lift(document), document["slide"] ?? -1, accuracy: 0.5,
                       "\(context): the surface isn't up by the slide alone: \(document)", line: line)
    }

    /// Where `key` (a row's bottom in the surface) is on the screen.
    static func onScreen(_ document: Document, _ key: String) -> Double {
        let paneTop: Double = document["screenY"] ?? 0
        let row: Double = document[key] ?? 0
        return paneTop - lift(document) + row
    }

    /// How far the surface is moved up in the pane's scroll view: its offset less its place.
    static func lift(_ document: Document) -> Double {
        let offsetY: Double = document["offsetY"] ?? 0
        let surfaceY: Double = document["surfaceY"] ?? 0
        return offsetY - surfaceY
    }

    /// The top of what covers the terminal's foot: the toolbar's keys and the agent's bar, and `others`.
    static func coverTop(_ others: Double...) -> Double {
        let tops = [LayoutAppProbe.frame("terminal.toolbar-key.0"), LayoutAppProbe.frame("agent.dock")]
            .compactMap { $0.map { Double($0.minY) } }
        return (tops + others).min() ?? 0
    }

    /// Drags `key`'s sheet by its top edge down to `y`, a fraction of the screen's height.
    private func dragSheetDown(_ key: String, toY fraction: CGFloat) {
        guard let frame = LayoutAppProbe.frame(key), let screen = AppHarness.root?.bounds else { return }
        FingerAppDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.minY + 6), to: CGPoint(x: frame.midX, y: screen.height * fraction),
            // Held still before the lift, so the sheet settles where the finger is rather than flinging past the
            // drawer to the bar (in process the lift kept the drag's speed and the sheet went to the bar).
            press: 0.1, duration: 0.4, hold: 0.3
        )
        AppHarness.spin(timeout: 0.5)
    }
}
