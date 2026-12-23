import UIKit
import XCTest
@testable import VoiceMux

/// The first alternate frame still has the shell's tall grid. Only the program's rows may be visible.
@MainActor
final class RedrawAlternateEntryAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAFullScreenProgramsFirstFrameShowsOnlyItsRows() throws {
        try launch()
        let mark = Probe.mark()
        let deadline = Date().addingTimeInterval(30)
        var rows = try XCTUnwrap(Probe.rows())
        while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            rows = try XCTUnwrap(Probe.rows())
        }
        let first = try capture()
        let document = Probe.document()
        let shotMark = Probe.mark()
        XCTAssertTrue((rows.rows.first ?? "").contains("alternate row 1"), "missing first alternate row")
        XCTAssertFalse(rows.isHeld, "a held picture hid the live rows")
        XCTAssertEqual(document["heldY"], -1)
        XCTAssertNotNil(document["contentHeight"])

        let policy = try event("clientSize.policy", since: mark) { $0["alt"] == "1" }
        let altRows = try XCTUnwrap(policy["alt_rows"].flatMap(Int.init))
        let shown = try XCTUnwrap(policy["visible_rows"].flatMap(Double.init))
        let factor = try XCTUnwrap(policy["factor"].flatMap(Double.init))
        let tallRows = Int((factor * shown - 1e-9).rounded(.up))
        XCTAssertGreaterThan(tallRows, altRows)
        let resized = try event("pane.resized", since: mark) { $0["tmux_cells"]?.hasSuffix("x\(altRows)") == true }
        XCTAssertGreaterThan(resized.number, shotMark, "the first frame was read after the program's rows came")
        let cell = try XCTUnwrap(document["cellHeight"])
        let screen = try XCTUnwrap(document["screenY"])
        let paneTop = try screen + XCTUnwrap(document["surfaceY"]) - XCTUnwrap(document["offsetY"])
        let bottom = try paneTop + XCTUnwrap(document["contentBottom"]) - Double(tallRows - altRows) * cell
        let phase = "mark=\(mark) policy=\(policy.number) shot=\(shotMark) resized=\(resized.number) "
            + "tall=\(tallRows) alt=\(altRows) cell=\(cell) top=\(paneTop) bottom=\(bottom)"
        try check(first, bottom: bottom, cell: cell, phase: phase)
    }

    private func event(_ name: String, since mark: Int, matching: (Probe.Event) -> Bool) throws -> Probe.Event {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let hit = Probe.events(since: mark).first(where: { $0.name == name && matching($0) }) { return hit }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return try XCTUnwrap(nil, "missing \(name) after \(mark)")
    }

    // No settling delay: take one complete image on the first matching read, before reading the document.
    private func capture() throws -> UIImage {
        let window = try XCTUnwrap(AppHarness.root)
        let scene = try XCTUnwrap(window.windowScene)
        let overlays = scene.windows.filter {
            !$0.isHidden && $0 !== window && $0.windowLevel >= window.windowLevel
                && !String(describing: type(of: $0)).contains("Keyboard")
        }.sorted { $0.windowLevel < $1.windowLevel }
        var complete = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            for layer in [window] + overlays {
                let frame = layer.convert(layer.bounds, to: window)
                if !layer.drawHierarchy(in: frame, afterScreenUpdates: true) { complete = false }
            }
        }
        XCTAssertTrue(complete, "incomplete first frame")
        return image
    }

    private func check(_ image: UIImage, bottom: CGFloat, cell: CGFloat, phase: String) throws {
        let key = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 5)).accessibilityFrame
        XCTAssertFalse(key.isEmpty)
        var band = CGRect(x: 8, y: bottom + 2, width: image.size.width / 2, height: key.minY - bottom - 4)
        let dock = AXDriver.find("agent.dock")?.accessibilityFrame
        if let dock, dock.intersects(band) { band.size.height = dock.minY - 2 - band.minY }
        XCTAssertGreaterThan(band.height, 8)
        let last = CGRect(x: band.minX, y: bottom - cell, width: band.width, height: cell)
        let ink = try share(image, last, "first-frame-last-row")
        let blank = try share(image, band, "first-frame-band")
        let evidence = XCTAttachment(string: phase + " size=\(image.size) key=\(key) dock=\(String(describing: dock)) "
            + "last=\(last) ink=\(ink) band=\(band) share=\(blank)")
        evidence.name = "first-frame-phase"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertGreaterThan(ink, 0.01, "the same image did not show the program's last row")
        XCTAssertLessThan(blank, 0.01, "the first frame shows rows below the program's own, under the toolbar")
    }

    private func share(_ image: UIImage, _ rect: CGRect, _ name: String) throws -> Double {
        XCTAssertTrue(CGRect(origin: .zero, size: image.size).contains(rect), "\(name) is outside the first image")
        let pixels = try XCTUnwrap(ScreenshotPixels(image, region: rect))
        let crop = XCTAttachment(image: pixels.image)
        crop.name = name
        crop.lifetime = .keepAlways
        add(crop)
        return pixels.contentShare()
    }

    private func launch() throws {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_TALL_SCREEN"] = "1"
        environment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "seed=1,latency=3000-3000"
        environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "100"
        environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = "alternate_after=12"
        environment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0],"zoomed":false}]"#
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        try requireInput()
        if KeyboardDriver.frame != nil {
            _ = try XCTUnwrap(Sched2.button("terminal.keyboard", timeout: 5))
            XCTAssertTrue(TouchDriver.tap("terminal.keyboard"))
            XCTAssertTrue(KeyboardDriver.waitForHidden(timeout: 5))
        }
        try requireUprightTerminal()
        XCTAssertNotNil(AXDriver.waitFor("terminal.log.events", timeout: 5))
        XCTAssertNotNil(AXDriver.find("terminal.pane.rows"))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, (Probe.rows()?.maxRow ?? 0) <= 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertGreaterThan(try XCTUnwrap(Probe.rows()).maxRow, 0, "no scrollback")
        XCTAssertNotNil(AXDriver.find("terminal.pane.document"))
    }

    private func requireUprightTerminal() throws {
        let terminal = try XCTUnwrap(AXDriver.waitFor("terminal.screen", timeout: 10))
        XCTAssertTrue(terminal.isAccessibilityElement)
        XCTAssertEqual(terminal.accessibilityLabel, "Terminal")
        let controls: UIAccessibilityTraits = [.button, .staticText, .image, .link, .adjustable, .searchField]
        XCTAssertTrue(terminal.accessibilityTraits.isDisjoint(with: controls))
        XCTAssertFalse(terminal is UIControl || terminal is UITextView)
        let root = try XCTUnwrap(AppHarness.root)
        AppHarness.spin(timeout: 4)
        if root.bounds.width > root.bounds.height {
            XCTAssertTrue(AppHarness.rotate(to: .portrait, timeout: 5))
            AppHarness.spin(timeout: 4)
        }
        XCTAssertGreaterThan(root.bounds.height, root.bounds.width)
    }

    private func requireInput() throws {
        let start = Date()
        while Date() < start.addingTimeInterval(10) {
            if AXDriver.find("terminal.input.ready") != nil { return }
            // The recovery actions also carry this identifier. Only a status text ends the wait.
            let failures = AXDriver.findAll { $0 == "terminal.status.failed" }
            if failures.contains(where: { $0.accessibilityTraits.contains(.staticText) }) {
                throw LaunchFailure.failed
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        // A late connection is diagnostic only. It never extends the launch deadline.
        let ready = AXDriver.findAll { $0 == "terminal.status.ready" }.contains {
            $0.accessibilityTraits.contains(.staticText)
        }
        let until = Date().addingTimeInterval(30)
        var late: TimeInterval?
        while Date() < until {
            if AXDriver.find("terminal.input.ready") != nil {
                late = Date().timeIntervalSince(start)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let log = Probe.keptEvents().map { "\($0.number) \($0.name)" }.joined(separator: "\n")
        let detail = XCTAttachment(string: "ready=\(ready) late=\(String(describing: late))\n\(log)")
        detail.name = "input-not-ready-log-events"
        detail.lifetime = .keepAlways
        add(detail)
        throw LaunchFailure.timeout
    }

    private enum LaunchFailure: Error { case failed, timeout }
}
