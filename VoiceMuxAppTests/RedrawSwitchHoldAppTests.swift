import UIKit
import XCTest
@testable import VoiceMux

/// Switches between a zoomed window's panes on the simulated tmux, and the hold over each: where its frame shows,
/// what ends it, and the rows shown once it ends (was RedrawSmoothnessUITests' pane switch tests). They read the
/// redraw log events and the pane probes the UI tests read, in process.
@MainActor
final class RedrawSwitchHoldAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    private static let zoomed = ["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT": "1"]
    private static let zoomedSlowLink = zoomed.merging(["VOICEMUX_UI_TEST_TMUX_NETWORK": "latency=300-300"]) { $1 }

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A switch between the panes of a zoomed window on the tall screen, from a pane whose rows travel: the switch's
    /// hold shows the pane left's frame where that pane showed it. It was placed at the arriving pane's travel.
    func testASwitchHoldsThePaneLeftsFrameWhereItShowedIt() {
        let environment = Self.zoomed.merging([
            "VOICEMUX_TALL_SCREEN": "1", "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "200"
        ]) { $1 }
        // Claude Code in each pane, which draws its box again 1.5 s after tmux widens the pane for the switch.
        Probe.launch(redraw: "ink_box=1500", panes: [0, 1], environment: environment)
        _ = Probe.waitForEvent("pane.resized", timeout: 15) { $0["tall"] == "true" }
        for (from, target) in [(0, 1), (1, 0)] {
            let before = Probe.stillDocument()
            guard let travel = before["travel"] else { return XCTFail("pane \(from): no travel in \(before)") }
            XCTAssertGreaterThan(travel, 0, "pane \(from)'s rows don't travel: \(before)")
            let shownTop = (before["surfaceY"] ?? 0) - (before["offsetY"] ?? 0)
            let mark = Probe.mark()
            Probe.goToPane(at: target)
            let heldTops = heldTopsUntilReleased(timeout: 3)
            _ = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10) {
                $0["cause"] == "pane_switch" && $0["frame"] == "leaving"
            }
            XCTAssertFalse(heldTops.isEmpty, "\(from) to \(target): no held frame was sampled")
            let misplaced = heldTops.filter { abs($0 - shownTop) > 0.5 }
            XCTAssertEqual(misplaced, [], "\(from) to \(target): the held frame isn't where pane \(from) showed it "
                + "(\(shownTop) pt in the pane, travel \(travel)): \(heldTops)")
            AppHarness.spin(timeout: 2)
        }
    }

    /// The held frame's tops in the pane, read on every turn of the run loop until one read after them has none
    /// held, or `timeout` passes.
    private func heldTopsUntilReleased(timeout: TimeInterval) -> [Double] {
        var heldTops: [Double] = []
        AppHarness.spin(timeout: timeout) {
            guard let held = Probe.document()["heldY"] else { return false }
            if held != -1 { heldTops.append(held) }
            return !heldTops.isEmpty && held == -1
        }
        return heldTops
    }

    /// A first switch to the hidden pane of a zoomed window whose shell is at its prompt: a shell doesn't reprint
    /// for tmux's widening, so the switch's hold ends once the pane has the size (`sized`), and none lasts 300 ms.
    func testASwitchToAShellsHiddenPaneEndsItsHoldsQuickly() {
        Probe.launch(redraw: "", panes: [0, 1], environment: Self.zoomed)
        let mark = Probe.mark()
        Probe.goToPane(at: 1)
        _ = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10) { $0["pane"] == "1" }
        AppHarness.spin(timeout: 3)
        let events = Probe.events(since: mark)
        XCTAssertTrue(
            events.contains { $0.name == "pane.resized" && $0["pane"] == "1" },
            "tmux didn't widen the pane for the switch"
        )
        let holds = events.filter { $0.name == "redraw.settled" && $0["pane"] == "1" }
        XCTAssertTrue(
            holds.contains { $0["cause"] == "pane_switch" }, "the switch tmux resized the pane for held nothing"
        )
        for hold in holds {
            if hold["cause"] == "pane_switch" { XCTAssertEqual(hold["ended"], "sized", "\(hold)") }
            let duration = Int(hold["duration_ms"] ?? "") ?? .max
            XCTAssertLessThan(
                duration, 300,
                "a \(hold["cause"] ?? "?") hold over the pane ended \(hold["ended"] ?? "?") after \(duration) ms"
            )
        }
    }

    /// Opens a zoomed window of two panes running a full-screen editor, goes to pane 1 and waits past the second a
    /// hidden pane's frame is kept for any switch, then goes back to pane 0; returns the mark before going back.
    private func switchBackToAFullScreenPane() -> Int {
        Probe.launch(redraw: "alt=editor", panes: [0, 1], environment: Self.zoomed)
        Probe.goToPane(at: 1)
        AppHarness.spin(timeout: 2.5)
        let mark = Probe.mark()
        Probe.goToPane(at: 0)
        return mark
    }

    /// A switch back to the hidden pane of a zoomed window whose program runs full screen: the switch's hold shows
    /// that pane's own screen as it hid (`kept`), not the pane left's.
    func testASwitchBackToAFullScreenPaneHoldsItsOwnScreen() {
        let mark = switchBackToAFullScreenPane()
        _ = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10) {
            $0["pane"] == "0" && $0["cause"] == "pane_switch"
        }
        let holds = Probe.events(since: mark).filter { $0.name == "redraw.settled" && $0["cause"] == "pane_switch" }
        XCTAssertEqual(holds.map { $0["frame"] ?? "none" }, ["kept"], "the switch held another screen: \(holds)")
        XCTAssertEqual(Probe.currentPaneIndex(), 0, "the switch didn't make pane 0 current")
    }

    /// A switch back to a full-screen program's pane that draws without pause: the switch's hold ends at the
    /// program's repaint for the size tmux gives the pane back, not at its cap, and the first screen shown after it
    /// is the repaint.
    func testASwitchBackToAFullScreenPaneEndsItsHoldAtTheRepaint() {
        let mark = switchBackToAFullScreenPane()
        let samples = Probe.sampleScreens(for: 1.5)
        let hold = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10) {
            $0["pane"] == "0" && $0["cause"] == "pane_switch"
        }
        XCTAssertEqual(hold?["ended"], "repainted", "\(hold.map(\.description) ?? "none")")
        XCTAssertLessThan(Int(hold?["duration_ms"] ?? "") ?? .max, 600, "\(hold.map(\.description) ?? "none")")
        let afterHold = samples.firstIndex(where: \.isHeld).map { samples[$0...] } ?? samples[...]
        let firstShown = afterHold.first { !$0.isHeld }
        XCTAssertEqual(
            firstShown?.top?.hasPrefix("pane 0 alternate row 1"), true,
            "the first screen after the hold wasn't the repaint: \(firstShown?.top ?? "none")"
        )
    }

    /// The widths of the rows shown unheld in `samples`, by `width`, and a log of every sample after `switched`.
    private func shownWidths(
        _ samples: [Probe.Sample], after switched: Date, width: (String?) -> Int
    ) -> (shown: [Int], log: String) {
        let log = samples.map {
            "\(Int($0.time.timeIntervalSince(switched) * 1000)) ms \($0.isHeld ? "held" : "shown") \(width($0.top))"
        }
        return (samples.filter { !$0.isHeld }.map { width($0.top) }, log.joined(separator: "\n"))
    }

    private static func rulerWidth(_ row: String?) -> Int { row?.filter { $0 == "=" }.count ?? 0 }

    private static func rowWidth(_ row: String?) -> Int {
        row.map { $0.trimmingCharacters(in: .whitespaces).count } ?? 0
    }

    /// A switch to the hidden pane of a zoomed window whose program draws its rows as wide as the pane, and again
    /// 800 ms after tmux gives it a new width: every screen of the pane shown unheld after the switch has its rows
    /// as wide as the window, the first one included. It showed them at the split width until the program drew.
    func testASwitchToAHiddenPaneShowsNoRowsAtItsSplitWidth() {
        Probe.launch(redraw: "rulers=800", panes: [0, 1], environment: Self.zoomed)
        let width = Self.rulerWidth(Probe.rows()?.rows.first)
        let drawn = Probe.rows().map(\.description) ?? ""
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rulers: \(drawn)")

        Probe.goToPane(at: 1)
        let switched = Date()
        let samples = Probe.sampleScreens(for: 1.5)
        let (shown, log) = shownWidths(samples, after: switched, width: Self.rulerWidth)
        attach(log, named: "rows-after-switch")
        XCTAssertEqual(shown.filter { $0 != width }, [], "the pane showed rows not \(width) wide: \(log)")
        XCTAssertEqual(Probe.currentPaneIndex(), 1, "the switch didn't make pane 1 current")
    }

    /// Switches to the hidden pane of a zoomed window running Claude Code, and back, over a link 300 ms each way:
    /// tmux's new width comes a round trip after the switch and Ink draws again for it soon after. Every screen shown
    /// unheld after either switch has its rows as wide as the window, the first one included.
    func testASwitchToAHiddenInkPaneOverASlowLinkShowsItsRowsOnlyAtTheNewWidth() {
        Probe.launch(redraw: "ink_box=30", panes: [0, 1], environment: Self.zoomedSlowLink)
        let width = Self.rowWidth(Probe.rows()?.rows.first)
        let drawn = Probe.rows().map(\.description) ?? ""
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rows: \(drawn)")

        for index in [1, 0] {
            Probe.goToPane(at: index)
            let switched = Date()
            let samples = Probe.sampleScreens(for: 2.5)
            let (shown, log) = shownWidths(samples, after: switched, width: Self.rowWidth)
            attach(log, named: "rows-after-switch-to-\(index)")
            XCTAssertFalse(shown.isEmpty, "pane \(index) never showed unheld: \(log)")
            XCTAssertEqual(shown.filter { $0 != width }, [], "pane \(index) showed rows not \(width) wide: \(log)")
            XCTAssertEqual(Probe.currentPaneIndex(), index, "the switch didn't make pane \(index) current")
        }
    }

    /// Four switches to an Ink pane over a slow link whose recapture after tmux continues the pane takes 750 ms, as
    /// on a phone: the hold waits for Ink's reprint in the recapture. Every screen shown unheld has its rows as wide
    /// as the window; the holds ended on quiet and showed Ink's rows at the split width.
    func testSwitchesToAnInkPaneWhoseRecaptureIsSlowShowItsRowsOnlyAtTheNewWidth() {
        Probe.launch(redraw: "ink_box=30,recapture_delay=750", panes: [0, 1], environment: Self.zoomedSlowLink)
        let width = Self.rowWidth(Probe.rows()?.rows.first)
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rows")

        var narrow: [String] = []
        for (step, index) in [1, 0, 1, 0].enumerated() {
            let mark = Probe.mark()
            Probe.goToPane(at: index)
            let switched = Date()
            let samples = Probe.sampleScreens(for: 2.5)
            let settled = Probe.events(since: mark).filter { $0.name == "redraw.settled" }.map {
                "\($0["cause"] ?? "?")/\($0["ended"] ?? "?")/\($0["duration_ms"] ?? "?")"
            }
            let (shown, log) = shownWidths(samples, after: switched, width: Self.rowWidth)
            attach((settled + [log]).joined(separator: "\n"), named: "rows-after-switch-\(step)-to-\(index)")
            XCTAssertFalse(shown.isEmpty, "switch \(step) never showed pane \(index) unheld")
            let wrong = shown.filter { $0 != width }
            if let first = wrong.first {
                narrow.append("switch \(step) to \(index) \(settled): \(wrong.count) narrow, first \(first)")
            }
            XCTAssertEqual(Probe.currentPaneIndex(), index, "the switch didn't make pane \(index) current")
            AppHarness.spin(timeout: 1)
        }
        XCTAssertEqual(narrow, [], "screens shown unheld with rows not \(width) wide")
    }

    /// Switches to the hidden pane of a zoomed window whose shell is at its prompt, and back, over a link 300 ms each
    /// way: the switch's hold waits for tmux's widening and ends once the pane has it (`sized`), not on quiet first.
    func testASwitchToAShellsHiddenPaneOverASlowLinkHoldsUntilThePaneHasItsSize() {
        Probe.launch(redraw: "", panes: [0, 1], environment: Self.zoomedSlowLink)
        for index in [1, 0] {
            let mark = Probe.mark()
            Probe.goToPane(at: index)
            let hold = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10) {
                $0["pane"] == "\(index)" && $0["cause"] == "pane_switch"
            }
            XCTAssertEqual(
                hold?["ended"], "sized",
                "the switch to pane \(index) ended before its size: \(hold.map(\.description) ?? "none")"
            )
            XCTAssertEqual(Probe.currentPaneIndex(), index, "the switch didn't make pane \(index) current")
            AppHarness.spin(timeout: 1.5)
        }
    }

    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension RedrawSwitchHoldAppTests {
    /// tmux 3.8 unzooms, switches and zooms again in one write. The app must never show the intermediate split,
    /// even for a frame, or size the client for it (was RedrawSmoothnessUITests).
    func testSwitchesBetweenZoomedPanesNeverShowTheWindowSplit() {
        Probe.launch(redraw: "ink_box=30", panes: [0, 1], environment: Self.zoomed)
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        var split: [String] = []
        for (step, index) in [1, 0, 1, 0].enumerated() {
            let mark = Probe.mark()
            choosePane(at: index)
            _ = Probe.waitForEvent("redraw.settled", since: mark, timeout: 10)
            XCTAssertEqual(choosePane(at: nil), index, "the switch didn't make pane \(index) current")
            let events = Probe.events(since: mark)
            let switched = events.filter { $0.name == "pane.switched" }.map { "zoomed=\($0["zoomed"] ?? "?")" }
            let policies = events.filter { $0.name == "clientSize.policy" }.map { "split=\($0["split"] ?? "?")" }
            attach((switched + policies).joined(separator: "\n"), named: "switch-\(step)-to-\(index)")
            XCTAssertEqual(switched.count, 1, "switch \(step) logged \(switched.count) pane switches")
            let shownSplit = switched.filter { $0 != "zoomed=true" } + policies.filter { $0 != "split=0" }
            if !shownSplit.isEmpty { split.append("switch \(step) to \(index): \(shownSplit)") }
            AppHarness.spin(timeout: 1)
        }
        XCTAssertEqual(split, [], "switches that showed the window split")
    }

    /// Touch the pane's Go To button. For a readback, find the row marked Current and touch its own Go To
    /// to close the menu without switching again, just as the UI test did.
    @discardableResult
    private func choosePane(at requested: Int?) -> Int? {
        let title = "terminal.navigation.title"
        let window = "terminal.navigation.window.window-0"
        guard Sched2.button(title, timeout: 5) != nil, TouchDriver.tap(title),
              Sched2.button(window) != nil, TouchDriver.tap(window) else { return nil }
        func buttons(connect: Bool) -> [NSObject] {
            AXDriver.findAll { $0.hasPrefix("terminal.navigation.pane.") && $0.hasSuffix(".connect") == connect }
                .filter(Sched2.isButton)
        }
        var selected: Int?
        var previous = CGRect.null
        let ready = AppHarness.spin(timeout: 3) {
            selected = requested ?? buttons(connect: false).firstIndex { $0.accessibilityValue == "Current" }
            let targets = buttons(connect: true)
            guard let selected, targets.indices.contains(selected) else { return false }
            let frame = targets[selected].accessibilityFrame
            defer { previous = frame }
            return !frame.isEmpty && frame == previous
        }
        guard ready else {
            XCTFail("no settled Go To button for the requested or current pane")
            return nil
        }
        TouchDriver.tap(at: CGPoint(x: previous.midX, y: previous.midY))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "pane menu stayed open")
        return selected
    }
}
