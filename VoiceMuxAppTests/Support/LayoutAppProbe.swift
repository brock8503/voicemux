import UIKit
import XCTest
@testable import VoiceMux

/// The layout checker in process (was `assertLayoutInvariants` in ComposerUITestSupport): the same pure checks
/// (`ComposerLayoutChecker`, shared from the UI tests), on a snapshot read from the app's accessibility frames, its
/// probes and the log events tap, with the keyboard's frame from UIKit's notifications (`KeyboardAppProbe`).
@MainActor
enum LayoutAppProbe {
    /// The probes' state before a step.
    static func mark() -> LayoutMark {
        let rows = value("terminal.pane.rows").flatMap(PaneRowsProbe.init)
        return LayoutMark(eventNumber: VoiceMuxLogTestTap.shared.lastNumber, unheldViewportMoves: rows?.unheld)
    }

    static func rows() -> PaneRowsProbe? { value("terminal.pane.rows").flatMap(PaneRowsProbe.init) }

    /// Every invariant `expect` asks for after `step`, on frames read once they stop moving; one failure for all.
    static func assertInvariants(
        after step: String, since mark: LayoutMark, expect: LayoutExpectations, in test: XCTestCase,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let (snapshot, settled) = settledSnapshot(since: mark)
        let violations = ComposerLayoutChecker.violations(in: snapshot, surface: .terminal, since: mark, expect: expect)
        guard !violations.isEmpty else { return }
        AppHarness.attachScreenshot("layout-\(step)", to: test)
        XCTFail(
            "\(step): \(violations.count) layout invariant(s) broken\(settled ? "" : " (frames still moving)"):\n"
                + violations.map { "  \($0)" }.joined(separator: " |"),
            file: file, line: line
        )
    }

    /// The screen once two reads 0.1 s apart agree and no keyboard transition is under way, within 3 s.
    static func settledSnapshot(since mark: LayoutMark) -> (LayoutSnapshot, settled: Bool) {
        var (previous, wasMoving) = snapshot(since: mark)
        var settled = false
        AppHarness.spin(timeout: 3) {
            AppHarness.spin(timeout: 0.1)
            let (next, isMoving) = snapshot(since: mark)
            defer { previous = next; wasMoving = isMoving }
            settled = !wasMoving && !isMoving && settleKey(next) == settleKey(previous)
            return settled
        }
        return (previous, settled)
    }

    private static func snapshot(since mark: LayoutMark) -> (LayoutSnapshot, Bool) {
        let screen = AppHarness.root?.bounds ?? .zero
        let surface = ComposerSurface.terminal
        let controls = (surface.requiredControls + [surface.historyKey].compactMap { $0 }).compactMap { key in
            AXDriver.find(key).map {
                ControlFrame(identifier: key, frame: $0.accessibilityFrame, isHittable: isHittable($0),
                             label: $0.accessibilityLabel ?? "")
            }
        }
        let toolbar = [frame("terminal.toolbar-key.0"), frame("terminal.keyboard")].compactMap { $0 }
            .min { $0.minY < $1.minY }
        let continuity = value("terminal.keyboard.continuity").flatMap(KeyboardContinuityProbe.init)
        let kept = LayoutLogEvent.parse(VoiceMuxLogTestTap.shared.text)
        let major = systemMajorVersion
        // The UI tests' keyboard element starts at its keys, `keyboardFrameOffset` below the frame the app is told.
        let offset = ComposerLayoutChecker.keyboardFrameOffset(systemMajorVersion: major, screen: screen)
        let snapshot = LayoutSnapshot(
            screen: screen,
            composer: frame(surface.prefix + ".bounds"),
            field: frame(surface.prefix + ".field"),
            controls: controls,
            keyboard: KeyboardAppProbe.frame.map {
                CGRect(x: $0.minX, y: $0.minY + offset, width: $0.width, height: $0.height - offset)
            },
            safeAreaBottom: continuity?.safeAreaBottom,
            spellingRow: frame(surface.prefix + ".spelling"),
            toolbar: toolbar,
            agentDock: frame("agent.dock"),
            agentDrawer: frame("agent.drawer"),
            rows: rows(),
            document: value("terminal.pane.document").flatMap(PaneDocumentProbe.init),
            events: kept.filter { $0.number > mark.eventNumber },
            oldestKeptEvent: kept.first?.number,
            serverFollowsClientSize: ProcessInfo.processInfo.environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] != nil,
            systemMajorVersion: major
        )
        return (snapshot, continuity?.isTransitioning ?? false)
    }

    private static func settleKey(_ snapshot: LayoutSnapshot) -> String {
        let frames = [snapshot.composer, snapshot.field, snapshot.keyboard, snapshot.spellingRow, snapshot.toolbar,
                      snapshot.agentDock, snapshot.agentDrawer] + snapshot.controls.map(\.frame)
        return frames.map { $0.map(ComposerLayoutChecker.describe) ?? "-" }.joined(separator: " ")
            + " inset=\(snapshot.safeAreaBottom ?? -1) document=\(snapshot.document?.text ?? "-")"
    }

    /// The simulator's iOS major version, for `ComposerLayoutChecker.keyboardFrameOffset`.
    static var systemMajorVersion: Int { Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "") ?? 26 }

    /// `AXDriver.isHittable`, except that a control whose activation point SwiftUI leaves infinite (the composer's
    /// first item while the pane is scrolled up) is hit-tested at its frame's centre, where XCUITest taps it.
    static func isHittable(_ element: NSObject) -> Bool {
        let point = element.accessibilityActivationPoint
        if point.x.isFinite, point.y.isFinite { return AXDriver.isHittable(element) }
        guard let root = AppHarness.root, !element.accessibilityElementsHidden else { return false }
        let frame = element.accessibilityFrame
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        guard root.bounds.contains(root.convert(centre, from: nil)) else { return false }
        for window in AppHarness.touchableWindows {
            guard let hit = window.accessibilityHitTest(window.convert(centre, from: nil), event: nil) as? NSObject
            else { continue }
            return isSelfOrInside(hit, element)
        }
        return false
    }

    private static func isSelfOrInside(_ object: NSObject, _ element: NSObject) -> Bool {
        if object === element { return true }
        if let view = object as? UIView, let owner = element as? UIView, view.isDescendant(of: owner) { return true }
        var children = (element.accessibilityElements as? [NSObject]) ?? []
        if let view = element as? UIView { children += view.subviews }
        return children.contains { isSelfOrInside(object, $0) }
    }

    /// Fails unless `key`'s element carries `trait`, as the UI tests' typed queries (`app.buttons`, `app.images`)
    /// required.
    static func assertTrait(
        _ key: String, _ trait: UIAccessibilityTraits, _ kind: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let element = AXDriver.find(key) else { return XCTFail("no \(key)", file: file, line: line) }
        XCTAssertTrue(element.accessibilityTraits.contains(trait), "\(key) isn't \(kind)", file: file, line: line)
    }

    static func frame(_ key: String) -> CGRect? { AXDriver.find(key)?.accessibilityFrame }
    static func value(_ key: String) -> String? { AXDriver.find(key)?.accessibilityValue }
}
