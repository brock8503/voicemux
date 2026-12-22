import UIKit
import XCTest
@testable import VoiceMux

/// The keyboard doesn't resize tmux. A held picture is optional, but a missing probe isn't.
@MainActor
final class KeyboardHeldCoverageAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe
    private typealias Coverage = HeldCoverageAppProbe.Coverage

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheKeyboardsHeldFramesCoverThePane() throws {
        try launch()
        XCTAssertNil(KeyboardDriver.frame, "the keyboard started up")
        let rise = try sample(raising: true)
        let fall = try sample(raising: false)
        HeldCoverageAppProbe.assertCover([("keyboard_up", rise), ("keyboard_down", fall)], mustHold: false, in: self)
    }

    private func launch() throws {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        environment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0],"zoomed":false}]"#
        environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = "reprint_on_resize"
        environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "300"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        _ = try XCTUnwrap(waitForInput(), "terminal input failed or was not ready within 10 seconds")
        if KeyboardDriver.frame != nil {
            try tapKeyboard()
            XCTAssertTrue(KeyboardDriver.waitForHidden(timeout: 5))
        }
        try checkTerminalMarker()
        let window = try XCTUnwrap(AppHarness.root)
        AppHarness.spin(timeout: 4)
        if window.bounds.width > window.bounds.height {
            XCTAssertTrue(AppHarness.rotate(to: .portrait, timeout: 5))
            AppHarness.spin(timeout: 4)
        }
        XCTAssertGreaterThan(window.bounds.height, window.bounds.width, "the terminal isn't upright")
        XCTAssertNotNil(AXDriver.waitFor("terminal.log.events", timeout: 5))
        XCTAssertNotNil(AXDriver.find("terminal.pane.rows"))
        XCTAssertTrue(AppHarness.spin(timeout: 5) { (Probe.rows()?.maxRow ?? 0) > 0 }, "no scrollback")
        XCTAssertNotNil(AXDriver.find("terminal.pane.document"))
    }

    private func waitForInput() -> NSObject? {
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        while Date() < deadline {
            if let input = AXDriver.find("terminal.input.ready") { return input }
            if AXDriver.find("terminal.status.failed") != nil { return nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        // Like the UI test, watch a late readiness for diagnostics only. It cannot pass the test.
        let readyStatus = AXDriver.find("terminal.status.ready") != nil
        let lateDeadline = Date().addingTimeInterval(30)
        var late: TimeInterval?
        while Date() < lateDeadline {
            if AXDriver.find("terminal.input.ready") != nil {
                late = Date().timeIntervalSince(started)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let events = Probe.keptEvents().map { "\($0.number) \($0.name)" }.joined(separator: "\n")
        let log = XCTAttachment(string: "statusReady=\(readyStatus) late=\(String(describing: late))\n\(events)")
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
        return nil
    }

    // GhosttyTerminalScreenAccessibilityMarker is the plain "Terminal" element, not text or a control.
    private func checkTerminalMarker() throws {
        let marker = try XCTUnwrap(AXDriver.waitFor("terminal.screen", timeout: 10))
        XCTAssertTrue(marker.isAccessibilityElement)
        XCTAssertEqual(marker.accessibilityLabel, "Terminal")
        let otherRoles: UIAccessibilityTraits = [.button, .staticText, .image, .link, .adjustable, .searchField]
        XCTAssertTrue(marker.accessibilityTraits.isDisjoint(with: otherRoles))
        XCTAssertFalse(marker is UIControl || marker is UITextView)
    }

    private func tapKeyboard() throws {
        _ = try XCTUnwrap(Sched2.button("terminal.keyboard", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("terminal.keyboard"))
    }

    private func sample(raising: Bool) throws -> [Coverage] {
        let before = try geometry()
        try tapKeyboard()
        if raising {
            _ = try XCTUnwrap(KeyboardDriver.waitForShown(timeout: 8))
        } else {
            XCTAssertTrue(KeyboardDriver.waitForHidden(timeout: 5))
        }
        return try observe(before: before, raising: raising)
    }

    // As in sampleHeldCoverage, the three seconds start after the keyboard has risen or fallen.
    private func observe(before: [String: Double], raising: Bool) throws -> [Coverage] {
        let height = KeyboardDriver.frame?.height ?? 0
        let start = ProcessInfo.processInfo.systemUptime
        let end = Date().addingTimeInterval(3)
        var samples: [Coverage] = []
        let cursorBefore = try XCTUnwrap(before["cursorBottom"])
        let picturesBefore = try XCTUnwrap(before["heldPicture"])
        var heldCursorY: [Double] = []
        var polls = 0
        while Date() < end, samples.count < 6 {
            let rows = try XCTUnwrap(Probe.rows(), "unreadable pane rows during keyboard transition")
            polls += 1
            if rows.isHeld {
                let during = try geometry()
                // The hold can end between the rows and geometry reads.
                if during["heldY"] != -1 {
                    if let first = samples.first?.picture, during["heldPicture"] != first { break }
                    let sample = Coverage(before: before, during: during)
                    samples.append(sample)
                    let hasCursor = during["heldAlternate"] != 1 && cursorBefore >= 0
                    heldCursorY.append(hasCursor ? sample.heldY + cursorBefore : -1)
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        RunLoop.current.run(until: end)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertGreaterThan(polls, 0)
        XCTAssertEqual(KeyboardDriver.frame != nil, raising, "keyboard state changed during sampling")
        let after = try geometry()
        let cursor = try XCTUnwrap(after["cursorBottom"])
        let surfaceY = try XCTUnwrap(after["surfaceY"])
        let offsetY = try XCTUnwrap(after["offsetY"])
        let liveY = cursor < 0 ? -1 : cursor + surfaceY - offsetY
        let report = XCTAttachment(string: "height=\(height) polls=\(polls) seconds=\(elapsed) liveCursorY=\(liveY) "
            + "picturesBefore=\(picturesBefore) heldCursorY=\(heldCursorY)")
        report.name = raising ? "keyboard_up" : "keyboard_down"
        report.lifetime = .keepAlways
        add(report)
        return samples
    }

    private func geometry() throws -> [String: Double] {
        let document = Probe.document()
        for key in ["contentHeight", "window", "surfaceHeight", "cellHeight"] {
            XCTAssertGreaterThan(try XCTUnwrap(document[key], key), 0, key)
        }
        var keys = ["surfaceY", "offsetY", "heldPicture", "heldY"]
        if document["heldY"] != -1 {
            keys += ["heldShownTop", "heldShownBottom", "heldCoverTop", "heldCoverBottom", "heldAlternate", "heldCause"]
        }
        for key in keys { _ = try XCTUnwrap(document[key], key) }
        XCTAssertTrue(document.values.allSatisfy(\.isFinite))
        return document
    }
}

/// The held-frame coverage check over a reconnect and a full-screen program's entry (was
/// RedrawSmoothnessHeldCoverageUITests'): a frame held over either shows the rows the pane showed and covers its
/// window. A transition that holds no frame passes; its report says so. Read in process, on every turn of the run
/// loop, so a short hold the UI test's slower reads miss is sampled here.
@MainActor
final class RedrawHeldCoverageAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A reconnect while scrolled up with a spinner: a frame held over the restored place covers the pane.
    func testAReconnectsHeldFrameCoversThePane() {
        Probe.launch(redraw: "spinner_fps=12", panes: [0], environment: [
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "600",
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "24",
            "VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP": "25",
            "VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT": "1"
        ])
        scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        // The pane's probes are gone while the connection is down, so sampling starts once it is back.
        let reconnect = HeldCoverageAppProbe.sample(for: 8, untilHoldEnds: true) {
            XCTAssertNotNil(
                AXDriver.waitFor("terminal.status.reconnecting", timeout: 30), "the connection never dropped"
            )
            XCTAssertTrue(
                AXDriver.waitForAbsence("terminal.status.reconnecting", timeout: 30), "the session never reconnected"
            )
        }
        HeldCoverageAppProbe.assertCover([("reconnect", reconnect)], mustHold: false, in: self)
    }

    /// A full-screen program's entry: a frame held over its first repaint covers the pane. It is measured from the
    /// held view's own placement (the probe's heldShown and heldCover), and a held picture of the program's screen
    /// from its top (heldAlternate).
    func testAFullScreenProgramsEntryHeldFrameCoversThePane() {
        Probe.launch(
            redraw: "alternate_after=12", panes: [0], environment: ["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "100"]
        )
        let entry = HeldCoverageAppProbe.sample(for: 20, untilHoldEnds: true) {}
        HeldCoverageAppProbe.assertCover([("alternate_entry", entry)], mustHold: false, in: self)
    }

    /// Slow drags down the terminal, a second apart, until the pane's history is scrolled at least `rows` rows up or
    /// `maxSwipes` are spent, as the UI test's `scrollUpIntoHistory(atLeast:maxSwipes:)` swipes.
    private func scrollUpIntoHistory(atLeast rows: Int, maxSwipes: Int) {
        guard let screen = AXDriver.waitForSettled("terminal.screen", timeout: 5) else {
            return XCTFail("no terminal screen to drag")
        }
        let frame = screen.accessibilityFrame
        for swipe in 1...maxSwipes {
            TouchDriver.drag(
                from: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3),
                to: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.7), steps: 30, stepDelay: 0.02
            )
            AppHarness.spin(timeout: 1)
            let now = Probe.rows()
            print("scrollUpIntoHistory: swipe \(swipe): \(now.map(\.description) ?? "no rows")")
            if let now, now.rowsAboveBottom >= rows { return }
        }
    }
}
