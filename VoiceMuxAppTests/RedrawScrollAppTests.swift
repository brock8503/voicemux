import UIKit
import XCTest
@testable import VoiceMux

/// A scrolled place in the busy pane (was RedrawSmoothnessUITests' tests of the same): a full clear keeps it, ↓
/// leaves none for a clear to put back and shows no count, and output during a drag waits below the finger. On the
/// simulated tmux, in process, read through `RedrawAppProbe` and the rows probe's move counts (`PaneRowsProbe`).
@MainActor
final class RedrawScrollAppTests: XCTestCase {
    typealias Probe = RedrawAppProbe
    typealias Document = [String: Double]
    /// When the full clear comes, in seconds after the attach, and the busy pane's bottom line then.
    static let clearAfter = 22
    static let clearBottomLine = 600 + 10 * clearAfter

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    /// Claude Code's full clear and reprint while scrolled up two screens: the pane holds the scrolled-up picture
    /// over the reprint and puts the place back under it, found by its rows. Every move of the viewport after the
    /// user's scroll is made with a frame held.
    func testAFullClearKeepsTheScrolledPlace() {
        launch(redraw: "clear_3j_after=\(Self.clearAfter)", scrollback: 600, settle: 0)
        let mark = Probe.mark()
        // 10, not the UI test's 6: an in-process slow swipe moves about 24 rows, so 6 reached only 142 and 145 of the
        // 166 rows (runs mc5-R2, mc5-head-app-b); the stop at two screens and the check below keep the clear window.
        scrollUp(screens: 2, maxSwipes: 10)
        guard let before = LayoutAppProbe.rows() else { return XCTFail("no rows probe") }
        XCTAssertGreaterThanOrEqual(before.maxRow - before.offset, 2 * before.length, "not two screens up: \(before)")
        let rowsAbove = before.maxRow - before.offset
        let bottom = (before.rows.first.flatMap(Self.lineNumber) ?? 0) + rowsAbove + before.length - 1
        let untilClear = Double(Self.clearBottomLine - bottom) / 10
        XCTAssertGreaterThan(untilClear, 1, "the clear came too soon after the swipes: \(before)")
        AppHarness.spin(timeout: min(max(untilClear, 0), 20) + 0.5)
        var place: Probe.Event?
        AppHarness.spin(timeout: 30) {
            place = Probe.events(since: mark).last { $0.name == "redraw.place" }
            return place != nil
        }
        guard let place else { return XCTFail("no redraw.place; before \(before)") }
        var after = LayoutAppProbe.rows()
        AppHarness.spin(timeout: 5) { after = LayoutAppProbe.rows(); return after?.isHeld == false }
        let cleared = Probe.events(since: mark).last { $0.name == "pane.cleared" }
        XCTAssertEqual(cleared?["held"], "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        XCTAssertEqual(place["found"], "true", "the place wasn't found: \(place.fields)")
        guard let after else { return XCTFail("no rows probe after") }
        XCTAssertFalse(after.isHeld, "the frame was still held 5 s after the place: \(after)")
        XCTAssertEqual(after.rows, before.rows, "the pane isn't at the rows it showed (\(before), \(after))")
        XCTAssertGreaterThan(after.sets, before.sets, "nothing moved the viewport: \(before), \(after)")
        XCTAssertEqual(after.unheld, before.unheld,
            "the viewport moved with no frame held over it: \(before), \(after)")
    }

    /// After ↓, with a spinner drawing and a full clear and reprint coming, the pane stays at its bottom and no place
    /// is put back: the button leaves the pane no kept place.
    func testTheScrollToBottomButtonLeavesNoPlaceForAClearToPutBack() {
        launch(redraw: "clear_3j_after=\(Self.clearAfter),spinner_fps=12", scrollback: 600, settle: 0,
               environment: ["VOICEMUX_TALL_SCREEN": "0"])
        slowSwipeDown()
        slowSwipeDown()
        AppHarness.spin(timeout: 1)
        XCTAssertGreaterThan(Probe.rows()?.rowsAboveBottom ?? 0, 0, "the swipes didn't scroll the pane up")
        let mark = Probe.mark()
        XCTAssertTrue(TouchDriver.tap("terminal.scrollToBottom", timeout: 3), "no ↓ button while scrolled up")
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 3),
            "the ↓ button stayed after its tap")
        let tapped = Date()
        var clearedAt: Date?
        var samples: [Probe.Rows] = []
        AppHarness.spin(timeout: Double(Self.clearAfter) + 20) {
            AppHarness.spin(timeout: 0.5)
            if let rows = Probe.rows() { samples.append(rows) }
            if clearedAt == nil, Probe.events(since: mark).contains(where: { $0.name == "pane.cleared" }) {
                clearedAt = Date()
            }
            guard let clearedAt else { return false }
            return Date().timeIntervalSince(clearedAt) >= 5 && Date().timeIntervalSince(tapped) >= 5
        }
        let events = Probe.events(since: mark)
        XCTAssertNotNil(clearedAt, "the pane never cleared")
        let put = events.last { $0.name == "redraw.place" }
        XCTAssertNil(put, "a clear put a place back after the ↓ button: \(put?.fields ?? [:])")
        for sample in samples where sample.rowsAboveBottom != 0 {
            XCTFail("the pane left its bottom after the ↓ button: \(sample)")
        }
    }

    /// Scrolled up while lines come, ↓ is the arrow alone: no count on screen or to VoiceOver. The count of lines
    /// that came goes on for tests; ↓ goes to the bottom and the count starts again; a toolbar key goes there too.
    func testTheScrollToBottomButtonShowsNoCountOfTheNewLines() {
        launch(redraw: "appends=8", scrollback: 400,
               environment: ["VOICEMUX_TALL_SCREEN": "0", "VOICEMUX_UI_TEST_NEW_ROWS": "1"])
        scrollUp(atLeast: 40, maxSwipes: 5)
        guard let button = AXDriver.waitFor("terminal.scrollToBottom", timeout: 3) else {
            return XCTFail("scrolling up didn't show the button")
        }
        let first = newLines()
        AppHarness.spin(timeout: 2)
        let second = newLines()
        XCTAssertGreaterThanOrEqual(second - first, 8, "the count didn't follow the output: \(first) then \(second)")
        XCTAssertLessThan(second - first, 30, "the count isn't the lines that came: \(first) then \(second)")
        XCTAssertEqual(button.accessibilityLabel, "Scroll to bottom", "the button says more than the arrow does")
        XCTAssertEqual(button.accessibilityValue ?? "", "", "the button carries a value")
        // Any label with " new", as the UI test's `label CONTAINS[c] ' new'` on its static texts; the new rows probe
        // (an other element, not a static text, so outside that query) is the one label left out.
        let counts = AXDriver.findAllByLabel {
            $0.range(of: " new", options: .caseInsensitive) != nil && $0 != "Terminal new rows below"
        }
        XCTAssertEqual(counts.compactMap(\.accessibilityLabel), [], "a count of new lines is on screen")

        TouchDriver.tap("terminal.scrollToBottom")
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 3), "↓ didn't take the pane down")
        AppHarness.spin(timeout: 1)
        XCTAssertEqual(Probe.rows()?.rowsAboveBottom, 0, "the pane didn't follow the output at its bottom")
        scrollUp(atLeast: 40, maxSwipes: 5)
        XCTAssertNotNil(AXDriver.waitFor("terminal.scrollToBottom", timeout: 3), "scrolling up again showed no button")
        XCTAssertLessThan(newLines(), second, "the count didn't start again from the bottom")
        TouchDriver.tap("terminal.toolbar-key.0")
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 3), "a toolbar key didn't go down")
    }

    // MARK: Helpers

    func launch(redraw: String, scrollback: Int, settle: TimeInterval = 4, environment: [String: String] = [:]) {
        var all = environment
        all["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)"
        Probe.launch(redraw: redraw, panes: [0], environment: all, settle: settle)
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 5)
    }

    /// XCUITest's slow swipe down: a drag down the middle of the terminal.
    func slowSwipeDown() {
        guard let frame = LayoutAppProbe.frame("terminal.screen") else { return XCTFail("no terminal screen") }
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3),
            to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.7), steps: 30, stepDelay: 0.02
        )
    }

    /// Slow swipes until the pane is `rows` rows (and `screens` lengths) up, or `maxSwipes` are spent; each waits for
    /// the scroll to settle (the viewport at one offset twice, nothing held).
    func scrollUp(atLeast rows: Int = 1, screens: Int = 0, maxSwipes: Int) {
        for _ in 1...maxSwipes {
            slowSwipeDown()
            var last = Probe.rows()
            AppHarness.spin(timeout: 5) {
                AppHarness.spin(timeout: 0.25)
                let now = Probe.rows()
                defer { last = now }
                return now?.offset == last?.offset && now?.isHeld == false
            }
            guard let now = Probe.rows() else { continue }
            if now.rowsAboveBottom >= max(rows, screens * now.length) { return }
        }
    }

    /// `terminal.scroll.newRows` (VOICEMUX_UI_TEST_NEW_ROWS): the lines that came below the scrolled-up pane.
    func newLines() -> Int {
        AXDriver.find("terminal.scroll.newRows")?.accessibilityValue.flatMap { Int($0) } ?? 0
    }

    static func lineNumber(_ row: String) -> Int? {
        guard let range = row.range(of: #"line (\d+)"#, options: .regularExpression) else { return nil }
        return Int(row[range].dropFirst("line ".count))
    }
}
