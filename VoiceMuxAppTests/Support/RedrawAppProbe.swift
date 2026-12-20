import UIKit
import XCTest
@testable import VoiceMux

/// The redraw UI tests' readers, in process: the log events the redraw tests count (`VoiceMuxLogTestTap`, the
/// source of `terminal.log.events`), the focused pane's rows and document probes (`terminal.pane.rows`,
/// `terminal.pane.document`), and the navigation menu's panes, as RedrawSmoothnessUITests reads them.
@MainActor
enum RedrawAppProbe {
    /// One line of the log events: its number, its event and its fields.
    struct Event: CustomStringConvertible {
        let number: Int
        let name: String
        let fields: [String: String]

        subscript(_ key: String) -> String? { fields[key] }
        var description: String { "\(number) \(name) \(fields)" }
    }

    /// `terminal.pane.rows`: the focused pane's viewport row, whether a frame is held over it, its filled rows and
    /// its top rows.
    struct Rows: CustomStringConvertible {
        let offset: Int
        let maxRow: Int
        let length: Int
        let isHeld: Bool
        let filledRows: Int
        let rows: [String]

        var rowsAboveBottom: Int { max(0, maxRow - offset) }
        var description: String {
            "\(offset)/\(maxRow)/\(length)\(isHeld ? " held" : "") filled=\(filledRows) \(rows)"
        }

        /// `text` as the probe gives it; nil when it isn't the probe's form.
        init?(_ text: String) {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let head = (lines.first ?? "").split(separator: " ")
            let state = (head.first ?? "").split(separator: "/").compactMap { Int($0) }
            guard state.count == 3 else { return nil }
            offset = state[0]
            maxRow = state[1]
            length = state[2]
            isHeld = head.contains("held=1")
            filledRows = head.first { $0.hasPrefix("filled=") }.flatMap { Int($0.dropFirst("filled=".count)) } ?? 0
            rows = Array(lines.dropFirst())
        }
    }

    /// What the screen showed at one moment: whether a frame was held over the pane, and the pane's top row.
    struct Sample {
        let time: Date
        let isHeld: Bool
        let top: String?
    }

    // MARK: Launch

    /// Opens the seeded session on the simulated server with `redraw`'s modes and `panes` in one window, as the UI
    /// test's `launch(redraw:scrollback:panes:)` does, waits `settle` seconds, and waits for the pane to show its
    /// content: rows above the viewport when `environment` seeds history, else a full viewport.
    static func launch(redraw: String, panes: [Int], environment: [String: String] = [:], settle: TimeInterval = 4) {
        let paneList = panes.map(String.init).joined(separator: ",")
        var all = environment
        all["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":["# + paneList + #"],"zoomed":false}]"#
        all["VOICEMUX_UI_TEST_TMUX_REDRAW"] = redraw
        AppHarness.launchSeededSimulatorTerminal(all)
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 10), "no terminal screen")
        AppHarness.spin(timeout: settle)
        XCTAssertNotNil(AXDriver.waitFor("terminal.log.events", timeout: 5), "no log events probe")
        XCTAssertNotNil(AXDriver.waitFor("terminal.pane.document", timeout: 5), "no pane document probe")
        let fromHistory = environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] != nil
        let filled = AppHarness.spin(timeout: 5) {
            rows().map { fromHistory ? $0.maxRow > 0 : $0.filledRows >= $0.length } ?? false
        }
        if !filled { print("RedrawAppProbe: the pane didn't fill in 5 s: \(rows().map(\.description) ?? "none")") }
    }

    // MARK: Events

    /// Every log event the tap keeps, oldest first.
    static func keptEvents() -> [Event] {
        VoiceMuxLogTestTap.shared.text.split(separator: "\n").compactMap { line -> Event? in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 2, let number = Int(words[0]) else { return nil }
            var fields: [String: String] = [:]
            for word in words.dropFirst(2) {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            return Event(number: number, name: words[1], fields: fields)
        }
    }

    /// The events after the one numbered `mark`; fails when the tap dropped some of them (it keeps its last 150).
    static func events(since mark: Int) -> [Event] {
        let kept = keptEvents()
        if mark > 0, let oldest = kept.first, oldest.number > mark + 1 {
            XCTFail("the log events tap dropped events after \(mark): the oldest it keeps is \(oldest.number)")
        }
        return kept.filter { $0.number > mark }
    }

    /// The newest event's number, to read what comes after it.
    static func mark() -> Int { VoiceMuxLogTestTap.shared.lastNumber }

    /// The first `name` event after `mark` that `matches`, once one comes within `timeout`.
    static func waitForEvent(
        _ name: String, since mark: Int = 0, timeout: TimeInterval, where matches: (Event) -> Bool = { _ in true }
    ) -> Event? {
        var found: Event?
        AppHarness.spin(timeout: timeout) {
            found = events(since: mark).first { $0.name == name && matches($0) }
            return found != nil
        }
        if found == nil { XCTFail("no \(name) within \(timeout) s") }
        return found
    }

    // MARK: Probes

    private static var probes: [String: NSObject] = [:]

    /// The probe view `key`, found once and found again when it left the window.
    private static func probe(_ key: String) -> NSObject? {
        if let view = probes[key] as? UIView, view.window != nil { return view }
        let found = AXDriver.find(key)
        probes[key] = found
        return found
    }

    static func rows() -> Rows? {
        probe("terminal.pane.rows")?.accessibilityValue.flatMap(Rows.init)
    }

    /// `terminal.pane.document`: the focused pane's geometry, in points.
    static func document() -> [String: Double] {
        var values: [String: Double] = [:]
        for pair in (probe("terminal.pane.document")?.accessibilityValue ?? "").split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2, let value = Double(parts[1]) { values[String(parts[0])] = value }
        }
        return values
    }

    /// The pane's document once two reads half a second apart agree.
    static func stillDocument(timeout: TimeInterval = 10) -> [String: Double] {
        var last = document()
        AppHarness.spin(timeout: timeout) {
            AppHarness.spin(timeout: 0.5)
            let now = document()
            defer { last = now }
            return now == last
        }
        return last
    }

    /// Reads the held frame and the top row on every turn of the run loop, for `seconds`.
    static func sampleScreens(for seconds: TimeInterval) -> [Sample] {
        let deadline = Date().addingTimeInterval(seconds)
        var samples: [Sample] = []
        while Date() < deadline {
            if let rows = rows() {
                samples.append(Sample(time: Date(), isHeld: rows.isHeld, top: rows.rows.first))
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return samples
    }

    // MARK: Navigation

    private static var paneRows: [NSObject] {
        AXDriver.findAll { $0.hasPrefix("terminal.navigation.pane.") && !$0.hasSuffix(".connect") }
    }

    private static var paneConnects: [NSObject] {
        AXDriver.findAll { $0.hasPrefix("terminal.navigation.pane.") && $0.hasSuffix(".connect") }
    }

    /// Opens the navigation menu on `windowName`'s panes.
    private static func openPanes(of windowName: String) {
        XCTAssertTrue(AXDriver.tap("terminal.navigation.title", timeout: 5), "no window part in the title")
        XCTAssertTrue(AXDriver.tap("terminal.navigation.window.\(windowName)", timeout: 3), "no window in the menu")
        XCTAssertTrue(AppHarness.spin(timeout: 3) { !paneConnects.isEmpty }, "no panes in the menu")
    }

    /// Goes to the window's pane at `index` (in the menu's order) through the navigation menu.
    static func goToPane(at index: Int, in windowName: String = "window-0") {
        openPanes(of: windowName)
        let connects = paneConnects
        guard connects.indices.contains(index) else { return XCTFail("no pane \(index) in the menu") }
        XCTAssertTrue(connects[index].accessibilityActivate(), "pane \(index)'s go to didn't activate")
    }

    /// The index of the window's current pane (in the menu's order), as the menu marks it; the menu is closed again
    /// by going to that pane, or, when it marks none, by its title, so no pane is gone to.
    static func currentPaneIndex() -> Int? {
        openPanes(of: "window-0")
        let index = paneRows.firstIndex { $0.accessibilityValue == "Current" }
        let connects = paneConnects
        if let index, connects.indices.contains(index) {
            _ = connects[index].accessibilityActivate()
        } else {
            _ = AXDriver.tap("terminal.navigation.title", timeout: 1)
            _ = AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 2)
        }
        return index
    }
}
