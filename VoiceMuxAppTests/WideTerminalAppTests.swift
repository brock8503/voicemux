import UIKit
import XCTest
@testable import VoiceMux

/// The terminal width setting (was WideTerminalUITests' tests of the same): over 100% tmux is sent the wider
/// columns and the window is laid out at its full width, wider than the screen, for the user to pan; at 100% a
/// sideways drag still switches windows. It reads the probes the UI tests read, in process: `terminal.pan`
/// ("<offset>/<maxOffset>"), `terminal.pane.document` (`cursorX`), `terminal.pane.rows` and the client size log
/// events; drags are touches.
@MainActor
final class WideTerminalAppTests: XCTestCase {
    /// `terminal.pan`: the pan's offset and how far it can go.
    struct Pan: CustomStringConvertible {
        let offset: CGFloat
        let maxOffset: CGFloat

        var description: String { "\(Int(offset))/\(Int(maxOffset))" }

        init?(_ text: String?) {
            let parts = (text ?? "").split(separator: "/").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            offset = CGFloat(parts[0])
            maxOffset = CGFloat(parts[1])
        }
    }

    /// The newest log event's number before this test's launch: only the events after it are the test's.
    private var launchMark = 0

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// At 200% tmux gets twice the screen's columns and the window runs a screen's width past it, shown from its
    /// left edge.
    func testAtTwiceTheWidthTheWindowIsWiderThanTheScreen() {
        launch(widthPercent: 200)
        guard let policy = waitForEvent("clientSize.policy", where: { $0["width_percent"] == "200" }),
              let columns = policy["cols"].flatMap(Int.init)
        else { return XCTFail("no size policy at 200% with columns") }
        XCTAssertGreaterThan(columns, 0)
        let sent = waitForEvent("clientSize.sent") { $0["cols"] == "\(2 * columns)" }
        XCTAssertEqual(sent?["cols"], "\(2 * columns)", "refresh-client -C didn't ask for twice the screen's columns")

        let screenWidth = self.screenWidth
        guard let pan = waitForPan(where: { $0.maxOffset >= 0.9 * screenWidth }) else { return }
        AppHarness.attachScreenshot("twice-the-width", to: self)
        XCTAssertEqual(pan.offset, 0, "the wide window isn't shown from its left edge: \(pan)")
        XCTAssertGreaterThanOrEqual(
            pan.maxOffset, 0.9 * screenWidth, "the window doesn't run a screen's width past the screen: \(pan)"
        )
    }

    /// At 100% a sideways drag switches to the next window, as before the setting.
    func testAtTheScreensWidthASidewaysDragStillSwitchesWindows() {
        launch(widthPercent: 100, windows: 2)
        guard let title = AXDriver.waitFor("terminal.navigation.title", timeout: 5) else {
            return XCTFail("no title")
        }
        XCTAssertTrue(title.accessibilityLabel?.hasSuffix("window-0") ?? false, title.accessibilityLabel ?? "")

        swipeLeft()
        let moved = AppHarness.spin(timeout: 10) { titleLabel().hasSuffix("window-1") }
        AppHarness.attachScreenshot("sideways-drag-at-the-width", to: self)
        XCTAssertTrue(moved, "the sideways drag didn't switch windows: \(titleLabel())")
        XCTAssertEqual(readPan()?.offset, 0, "the window panned at 100%: \(String(describing: readPan()))")
    }

    /// At 200% a table wider than the screen lies whole on the terminal's rows, and panning brings its right end
    /// into view. Its rows are 96 columns, ending in a marker; where the marker shows is worked out from the cursor,
    /// which waits at the start of the row after the table, and the window's cell width.
    func testATableWiderThanTheScreenIsReadableByPanning() {
        let tableColumns = 96
        let marker = "#END#"
        launch(widthPercent: 200, lineWidth: tableColumns, environment: ["VOICEMUX_UI_TEST_TMUX_LINE_END": marker])
        guard let columns = screenColumns() else { return }
        XCTAssertGreaterThanOrEqual(2 * columns, tableColumns, "the table doesn't fit the window at 200%")
        XCTAssertLessThan(columns, tableColumns - marker.count, "the marker fits on the screen")
        guard let start = waitForPan(where: { $0.maxOffset > 0 }) else { return }
        XCTAssertEqual(start.offset, 0, "the window isn't shown from its left edge: \(start)")

        // A row of the table on one terminal row, the marker at its end.
        var row = ""
        AppHarness.spin(timeout: 15) {
            row = RedrawAppProbe.rows()?.rows.first { $0.hasSuffix(marker) } ?? ""
            return !row.isEmpty
        }
        XCTAssertTrue(row.hasSuffix(marker), "no row of the table ends in its marker: \(row)")
        XCTAssertEqual(row.count, tableColumns, "the table's row isn't whole on one row: \(row)")

        // Where the marker's columns show on the screen, at the pan it is read at.
        let width = screenWidth
        let cellWidth = (start.maxOffset + width) / CGFloat(2 * columns)
        func markerSpan() -> ClosedRange<CGFloat> {
            let rowStart = CGFloat(RedrawAppProbe.document()["cursorX"] ?? -1)
            return (rowStart + CGFloat(tableColumns - marker.count) * cellWidth)
                ... (rowStart + CGFloat(tableColumns) * cellWidth)
        }
        let hidden = markerSpan()
        XCTAssertGreaterThanOrEqual(hidden.lowerBound, width, "the marker shows before any pan: \(hidden)")

        var pan = start
        for _ in 0..<4 where pan.offset < pan.maxOffset {
            swipeLeft()
            pan = waitForPanToRest(after: pan)
        }
        let shown = markerSpan()
        AppHarness.attachScreenshot("table-panned-to-its-right-end", to: self)
        XCTAssertEqual(pan.offset, pan.maxOffset, "the drags didn't reach the right edge: \(pan)")
        XCTAssertGreaterThanOrEqual(shown.lowerBound, 0, "the marker is left of the view at \(pan): \(shown)")
        XCTAssertLessThanOrEqual(shown.upperBound, width, "the marker is right of the view at \(pan): \(shown)")
    }

    /// Settings' slider widens the terminal that is open: at its far end the label reads 200% and twice the
    /// screen's columns, and back on the terminal the window runs past the screen.
    func testTheWidthSliderWidensTheOpenTerminal() {
        launch(widthPercent: 100)
        guard let columns = screenColumns() else { return }
        _ = waitForPan { $0.maxOffset == 0 }

        AppHarness.openSettingsFromTerminal()
        let window = AppHarness.root?.bounds ?? .zero
        AXDriver.scroll("settings.form") {
            guard let slider = AXDriver.find("settings.terminal-width") else { return false }
            return window.insetBy(dx: 0, dy: 60).contains(slider.accessibilityFrame)
        }
        guard AXDriver.waitForSettled("settings.terminal-width", timeout: 3) != nil else {
            return XCTFail("no terminal width slider in Settings")
        }
        XCTAssertEqual(widthLabel(), "100% \u{00B7} \(columns) columns")

        let widened = "200% \u{00B7} \(2 * columns) columns"
        // A drag past the end leaves the slider at its top; one that fell short is made again.
        for _ in 0..<3 where !widthLabel().hasPrefix("200%") {
            dragSliderToItsTop()
            AppHarness.spin(timeout: 2) { widthLabel() == widened }
        }
        XCTAssertTrue(AppHarness.spin(timeout: 5) { widthLabel() == widened }, "the label reads \(widthLabel())")
        AppHarness.attachScreenshot("width-slider", to: self)

        XCTAssertTrue(TouchDriver.tap("terminal.settings.done"))
        XCTAssertTrue(AXDriver.waitForAbsence("settings.terminal-width", timeout: 5), "Settings didn't close")
        let sent = waitForEvent("clientSize.sent") { $0["cols"] == "\(2 * columns)" }
        XCTAssertEqual(sent?["cols"], "\(2 * columns)", "tmux wasn't sent twice the screen's columns")
        let pan = waitForPan { $0.maxOffset > 0 }
        AppHarness.attachScreenshot("widened-by-the-slider", to: self)
        XCTAssertGreaterThan(pan?.maxOffset ?? 0, 0, "the open terminal didn't widen: \(String(describing: pan))")
    }

    // MARK: Launch

    /// Opens the seeded session on the simulated server at the terminal width `widthPercent`, as the UI tests'
    /// `launch(widthPercent:)` does: `windows` one-pane windows ("window-0" on, then "window-1"), each with 40 lines
    /// of history `lineWidth` long.
    private func launch(
        widthPercent: Int, windows: Int = 1, lineWidth: Int = 400, environment: [String: String] = [:]
    ) {
        let windowList = (0..<windows).map { index in
            #"{"id":\#(index),"index":\#(index),"name":"window-\#(index)","panes":[\#(index)]}"#
        }
        launchMark = RedrawAppProbe.mark()
        AppHarness.launchSeededSimulatorTerminal(environment.merging([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": "[\(windowList.joined(separator: ","))]",
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "40",
            "VOICEMUX_UI_TEST_TMUX_LINE_WIDTH": "\(lineWidth)",
            "VOICEMUX_UI_TEST_TERMINAL_WIDTH": "\(widthPercent)",
            "VOICEMUX_UI_TEST_SCROLL_POSITION": "1"
        ]) { $1 })
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 10), "no terminal screen")
        AppHarness.spin(timeout: 3)
        XCTAssertNotNil(AXDriver.waitFor("terminal.log.events", timeout: 5), "no log events probe")
    }

    // MARK: Instruments

    private var screenWidth: CGFloat { AppHarness.root?.bounds.width ?? 0 }

    private func titleLabel() -> String {
        AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? ""
    }

    private func widthLabel() -> String {
        AXDriver.find("settings.terminal-width.value")?.accessibilityLabel ?? ""
    }

    /// The screen's columns at 100%, from the size policy.
    private func screenColumns() -> Int? {
        guard let columns = waitForEvent("clientSize.policy")?["cols"].flatMap(Int.init) else {
            XCTFail("the policy has no columns")
            return nil
        }
        XCTAssertGreaterThan(columns, 0)
        return columns
    }

    /// The latest `name` event since the launch that `matches`, once there is one within `timeout`.
    private func waitForEvent(
        _ name: String, timeout: TimeInterval = 15, where matches: (RedrawAppProbe.Event) -> Bool = { _ in true }
    ) -> RedrawAppProbe.Event? {
        var found: RedrawAppProbe.Event?
        AppHarness.spin(timeout: timeout) {
            found = RedrawAppProbe.keptEvents().last { $0.number > launchMark && $0.name == name && matches($0) }
            return found != nil
        }
        if found == nil {
            let names = RedrawAppProbe.keptEvents().filter { $0.number > launchMark }.map(\.description)
            XCTFail("no matching \(name) within \(timeout) s; events: \(names)")
        }
        return found
    }

    private func readPan() -> Pan? {
        Pan(AXDriver.find("terminal.pan")?.accessibilityValue)
    }

    /// Reads the pan until `matches` holds, or returns the last read once `timeout` passes (the caller's
    /// assertions then fail with their own messages); nil with no pan probe.
    private func waitForPan(timeout: TimeInterval = 15, where matches: (Pan) -> Bool) -> Pan? {
        var pan = readPan()
        AppHarness.spin(timeout: timeout) {
            pan = readPan()
            return pan.map(matches) ?? false
        }
        if pan == nil { XCTFail("no pan probe") }
        return pan
    }

    /// The pan once two reads a quarter second apart agree and it lies within its range.
    private func waitForPanToRest(after fallback: Pan, timeout: TimeInterval = 3) -> Pan {
        var last = readPan()
        var previous = last
        let rested = AppHarness.spin(timeout: timeout) {
            AppHarness.spin(timeout: 0.25)
            previous = last
            last = readPan()
            guard let last, let previous else { return false }
            return last.offset == previous.offset && last.maxOffset == previous.maxOffset
                && (0...last.maxOffset).contains(last.offset)
        }
        if !rested { XCTFail("the pan never came to rest in \(timeout) s: \(String(describing: last))") }
        return last ?? fallback
    }

    /// XCUITest's slow swipe left on the terminal: a drag right to left across its middle.
    private func swipeLeft() {
        guard let frame = AXDriver.find("terminal.screen")?.accessibilityFrame else { return XCTFail("no terminal") }
        TouchDriver.drag(
            from: CGPoint(x: frame.minX + frame.width * 0.8, y: frame.midY),
            to: CGPoint(x: frame.minX + frame.width * 0.2, y: frame.midY), steps: 20, stepDelay: 0.02
        )
    }

    /// The slider's thumb (half a thumb in from where its value puts it) dragged past the track's trailing end,
    /// held there, then lifted, as XCUIElement.dragToItsTop does.
    private func dragSliderToItsTop() {
        guard let frame = AXDriver.waitForSettled("settings.terminal-width", timeout: 3)?.accessibilityFrame else {
            return XCTFail("no slider")
        }
        let range = TerminalSettings.terminalWidthPercentRange
        let percent = CGFloat(Int(widthLabel().prefix { $0.isNumber }) ?? range.lowerBound)
        let fraction = (percent - CGFloat(range.lowerBound)) / CGFloat(range.upperBound - range.lowerBound)
        let thumbRadius: CGFloat = 14
        let thumb = CGPoint(x: frame.minX + thumbRadius + fraction * (frame.width - 2 * thumbRadius), y: frame.midY)
        TouchDriver.drag(
            from: thumb, to: CGPoint(x: frame.maxX + 16, y: frame.midY), hold: 0.1, steps: 20, stepDelay: 0.02
        )
    }
}
