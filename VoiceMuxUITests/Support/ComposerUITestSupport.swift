import UIKit
import XCTest

// The live layer of the layout checker: it reads the screen once its frames settle and reports
// `ComposerLayoutChecker`'s violations for a step. Then the terminal composer's launch and focus helpers, on
// `VoiceMuxAppUITests` because they share its keyboard helpers.

// MARK: Layout checker

@MainActor
extension VoiceMuxUITestCase {
    /// The probes' state before a step: run the step after it, then `assertLayoutInvariants(since:)`.
    func layoutMark(file: StaticString = #filePath, line: UInt = #line) -> LayoutMark {
        let snapshot = try? app.snapshot()
        let elements = snapshot.map { Self.elements(in: $0).byIdentifier } ?? [:]
        let events = (elements["terminal.log.events"]?.value as? String).map(LayoutLogEvent.parse)
        let rows = (elements["terminal.pane.rows"]?.value as? String).flatMap(PaneRowsProbe.init)
        if events == nil { XCTFail("no terminal.log.events probe to mark", file: file, line: line) }
        return LayoutMark(eventNumber: events?.last?.number ?? 0, unheldViewportMoves: rows?.unheld)
    }

    /// Checks every invariant `expect` asks for after `step`, on frames read once they stop moving, and fails
    /// once for all violations not expected, naming the step, each invariant and its numbers. Each invariant in
    /// `expect.knownFailures` is reported inside its own strict `XCTExpectFailure`.
    func assertLayoutInvariants(
        _ surface: ComposerSurface,
        after step: String,
        since mark: LayoutMark,
        expect: LayoutExpectations,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let (snapshot, settled) = readLayoutSnapshot(surface, since: mark)
        let violations = ComposerLayoutChecker.violations(in: snapshot, surface: surface, since: mark, expect: expect)
        let unsettled = settled ? "" : " (frames still moving after \(Self.layoutSettleTimeout) s)"

        // An expected failure still stops a test that doesn't continue after failures, which would leave the other
        // known invariants and every unexpected violation unreported: they are all recorded first, with the test
        // continuing, and only the unexpected ones' failure stops it.
        let continues = continueAfterFailure
        continueAfterFailure = true
        // A check that couldn't run says nothing about a known bug, so it always fails as itself; so does a keyboard
        // reference in doubt, unless the step names it for a bug in the app's own inset.
        func expectable(_ violation: LayoutViolation) -> Bool {
            !violation.isUncheckable && (!violation.invariant.isNeverExpected || expect.names(violation.invariant))
        }
        let tolerance = XCTExpectedFailure.Options()
        tolerance.isStrict = false
        for (failures, options) in [(expect.knownFailures, XCTExpectedFailure.Options()), (expect.toleratedFailures, tolerance)] {
            for (invariant, reason) in failures.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                let known = violations.filter { $0.invariant == invariant && expectable($0) }
                XCTExpectFailure("\(step): \(reason)", options: options) {
                    for violation in known {
                        XCTFail("\(step): \(violation)\(unsettled)", file: file, line: line)
                    }
                }
            }
        }
        continueAfterFailure = continues
        let unexpected = violations.filter {
            !expectable($0) || (expect.knownFailures[$0.invariant] == nil && expect.toleratedFailures[$0.invariant] == nil)
        }
        guard !unexpected.isEmpty else { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "layout-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail(
            "\(step): \(unexpected.count) layout invariant(s) broken\(unsettled):\n"
                + unexpected.map { "  \($0)" }.joined(separator: "\n"),
            file: file, line: line
        )
    }

    /// How long frames may keep moving before the checker reads them as they are.
    static var layoutSettleTimeout: TimeInterval { 3 }

    /// The screen as the checks read it, once two reads 100 ms apart agree on the frames and the app reports no
    /// keyboard transition under way (`terminal.keyboard.continuity`'s `transitionActive` and
    /// `awaitingSystemKeyboard`), within `layoutSettleTimeout`; and whether that happened.
    func readLayoutSnapshot(_ surface: ComposerSurface, since mark: LayoutMark) -> (LayoutSnapshot, settled: Bool) {
        let deadline = Date().addingTimeInterval(Self.layoutSettleTimeout)
        var (previous, wasTransitioning) = takeLayoutSnapshot(surface, since: mark)
        var settled = false
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let (next, isTransitioning) = takeLayoutSnapshot(surface, since: mark)
            if !wasTransitioning, !isTransitioning, Self.settleKey(next) == Self.settleKey(previous) {
                previous = next
                settled = true
                break
            }
            previous = next
            wasTransitioning = isTransitioning
        }
        // Hittability isn't in an element snapshot: asked of the live controls, once.
        previous.controls = previous.controls.map { control in
            let element = app.descendants(matching: .any)[control.identifier].firstMatch
            return ControlFrame(
                identifier: control.identifier, frame: control.frame, isHittable: element.isHittable, label: control.label
            )
        }
        return (previous, settled)
    }

    /// One read of the screen, and whether the app reported a keyboard transition under way.
    private func takeLayoutSnapshot(
        _ surface: ComposerSurface, since mark: LayoutMark
    ) -> (LayoutSnapshot, isTransitioning: Bool) {
        let root = try? app.snapshot()
        let found = root.map(Self.elements) ?? (byIdentifier: [:], keyboard: nil)
        let elements = found.byIdentifier
        let screen = root?.frame ?? app.frame
        func frame(_ identifier: String) -> CGRect? { elements[identifier]?.frame }
        func value(_ identifier: String) -> String? { elements[identifier]?.value as? String }

        // The live element's frame: the snapshot's is unturned in landscape (`LayoutSnapshot.keyboard`).
        let liveKeyboard = app.keyboards.firstMatch
        let keyboardFrame = found.keyboard != nil && liveKeyboard.exists ? liveKeyboard.frame : nil
        let keyboardOnScreen = keyboardFrame.flatMap { $0.height > 100 && $0.intersects(screen) ? $0 : nil }
        let controls = (surface.requiredControls + [surface.historyKey].compactMap { $0 }).compactMap { identifier in
            elements[identifier].map {
                ControlFrame(identifier: identifier, frame: $0.frame, isHittable: true, label: $0.label)
            }
        }
        // The toolbar row's top: its first key's and the keyboard button's, whichever is higher.
        let toolbar = [frame("terminal.toolbar-key.0"), frame("terminal.keyboard")].compactMap { $0 }
            .min { $0.minY < $1.minY }
        let continuity = value("terminal.keyboard.continuity").flatMap(KeyboardContinuityProbe.init)
        let kept = value("terminal.log.events").map(LayoutLogEvent.parse)
        let snapshot = LayoutSnapshot(
            screen: screen,
            composer: frame(surface.prefix + ".bounds"),
            field: frame(surface.prefix + ".field"),
            controls: controls,
            keyboard: keyboardOnScreen,
            safeAreaBottom: continuity?.safeAreaBottom,
            spellingRow: frame(surface.prefix + ".spelling"),
            toolbar: toolbar,
            agentDock: frame("agent.dock"),
            agentDrawer: frame("agent.drawer"),
            rows: value("terminal.pane.rows").flatMap(PaneRowsProbe.init),
            document: value("terminal.pane.document").flatMap(PaneDocumentProbe.init),
            events: kept?.filter { $0.number > mark.eventNumber },
            oldestKeptEvent: kept?.first?.number,
            serverFollowsClientSize: app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] != nil,
            systemMajorVersion: Self.systemMajorVersion
        )
        return (snapshot, continuity?.isTransitioning ?? false)
    }

    /// The simulator's iOS major version: the test runner runs on the same simulator as the app.
    private static var systemMajorVersion: Int {
        Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "") ?? 26
    }

    /// What must agree between two reads for the frames to count as settled: every frame the checks read, the
    /// keyboard inset, and the pane's scroll geometry. Not the rows' text or the events, which a spinner moves.
    private static func settleKey(_ snapshot: LayoutSnapshot) -> String {
        let frames = [snapshot.composer, snapshot.field, snapshot.keyboard, snapshot.spellingRow, snapshot.toolbar,
                      snapshot.agentDock, snapshot.agentDrawer] + snapshot.controls.map(\.frame)
        return frames.map { $0.map(ComposerLayoutChecker.describe) ?? "-" }.joined(separator: " ")
            + " inset=\(snapshot.safeAreaBottom ?? -1) document=\(snapshot.document?.text ?? "-")"
    }

    /// One depth-first walk: the first element with each identifier, as `descendants(matching: .any)[id]
    /// .firstMatch` finds it, and the first keyboard, as `app.keyboards.firstMatch`.
    private static func elements(
        in root: XCUIElementSnapshot
    ) -> (byIdentifier: [String: XCUIElementSnapshot], keyboard: XCUIElementSnapshot?) {
        var found: [String: XCUIElementSnapshot] = [:]
        var keyboard: XCUIElementSnapshot?
        var stack = [root]
        while let element = stack.popLast() {
            if !element.identifier.isEmpty, found[element.identifier] == nil { found[element.identifier] = element }
            if keyboard == nil, element.elementType == .keyboard { keyboard = element }
            stack.append(contentsOf: element.children.reversed())
        }
        return (found, keyboard)
    }
}

// MARK: Terminal and composer

extension VoiceMuxAppUITests {
    /// The seeded session on a simulated server whose pane follows the client's size (`redraw`, empty for a plain
    /// pane: any value makes the server answer a client size, so a resize would show in `terminal.log.events`),
    /// with `scrollback` lines of history, a shell history (the composer row's history key shows only for a pane
    /// with commands to list), the keyboard down and the layout probes on screen.
    func launchSimulatedTerminalForLayout(
        scrollback: Int = 100, redraw: String = "", panes: [Int] = [0], settle: TimeInterval = 3
    ) {
        let paneList = panes.map(String.init).joined(separator: ",")
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":["# + paneList + #"]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = redraw
        if scrollback > 0 { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)" }
        if app.launchEnvironment["VOICEMUX_UI_TEST_SHELL_HISTORY"] == nil {
            app.launchEnvironment["VOICEMUX_UI_TEST_SHELL_HISTORY"] = ["ls", "git status"].joined(separator: "\u{1e}")
        }
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        for probe in ["terminal.log.events", "terminal.pane.rows", "terminal.pane.document", "terminal.keyboard.continuity"] {
            XCTAssertTrue(app.descendants(matching: .any)[probe].firstMatch.waitForExistence(timeout: 5), "no \(probe) probe")
        }
    }

    /// The composer's text view.
    func composerField(_ surface: ComposerSurface) -> XCUIElement {
        app.textViews[surface.prefix + ".field"]
    }

    /// Opens the terminal's composer from the toolbar, which leaves the keyboard as it was.
    func openTerminalComposer(file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no composer toggle", file: file, line: line)
        toggle.tap()
        XCTAssertTrue(
            composerField(.terminal).waitForExistence(timeout: 5), "the composer didn't open", file: file, line: line
        )
    }

    /// Taps the composer's field and waits for the software keyboard.
    func focusComposer(_ surface: ComposerSurface, file: StaticString = #filePath, line: UInt = #line) {
        let field = composerField(surface)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no \(surface.prefix) field", file: file, line: line)
        field.tap()
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 8), "the composer took no keyboard", file: file, line: line
        )
        continuePastKeyboardTutorial()
    }
}
