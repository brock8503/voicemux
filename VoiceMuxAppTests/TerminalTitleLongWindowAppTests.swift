import UIKit
import XCTest
@testable import VoiceMux

/// The terminal title beside a long window name: the session, shortened to its least ("u…st"), is drawn
/// whole, not cut again by SwiftUI to "u……". The title's font is monospaced, so the session's four
/// characters measure four sixths of the pane's " › zsh". (TerminalTitleLongWindowUITests, moved in process.)
@MainActor
final class TerminalTitleLongWindowAppTests: XCTestCase {
    private let longWindows =
        #"[{"id":0,"index":0,"name":"a-really-long-window-name-for-the-deploy-pipeline","panes":[0]}]"#

    func testTheShortenedSessionIsDrawnWholeAtTheDefaultTextSize() throws {
        try assertSessionDrawnWhole(size: nil)
    }

    func testTheShortenedSessionIsDrawnWholeAtAccessibilityLarge() throws {
        try assertSessionDrawnWhole(size: .accessibilityLarge)
    }

    private func inputReady() -> Bool {
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            if Sched2.hasTrait("terminal.status.failed", .staticText) {
                XCTFail("Terminal failed before input became ready")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        // A late marker is diagnostic only, never permission to proceed with measuring the title.
        let status = Sched2.hasTrait("terminal.status.ready", .staticText)
        let end = Date().addingTimeInterval(30)
        var late: TimeInterval?
        while Date() < end {
            if AXDriver.find("terminal.input.ready") != nil {
                late = Date().timeIntervalSince(started)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let events = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }
        let timing = "statusReady=\(status) late=\(String(describing: late))"
        let evidence = XCTAttachment(string: ([timing] + events).joined(separator: "\n"))
        evidence.name = "input-not-ready-log-events"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTFail("Terminal input wasn't ready within 10 seconds")
        return false
    }

    private func assertSessionDrawnWhole(size: UIContentSizeCategory?) throws {
        // Match AgentUITestCase's check-in override without leaking it into the next launch.
        let key = AgentCheckInSettingsRow.isEnabledKey
        let defaults = UserDefaults.standard
        let previous = defaults.persistentDomain(forName: try XCTUnwrap(Bundle.main.bundleIdentifier))?[key]
        defaults.set(false, forKey: key)
        defer {
            AppHarness.tearDown()
            defaults.set(previous, forKey: key)
        }

        let environment = AppHarness.seededServerEnvironment.merging([
            "VOICEMUX_UI_TEST_INPUT_READY": "1",
            "VOICEMUX_UI_TEST_DOCKED_LAUNCH": "1",
            "VOICEMUX_UI_TEST_AGENT_SCRIPT": "echo",
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": longWindows
        ]) { _, new in new }
        AppHarness.launch(environment, contentSize: size)
        let category = try XCTUnwrap(AppHarness.root?.traitCollection.preferredContentSizeCategory)
        if let size { XCTAssertEqual(category, size) } else { XCTAssertFalse(category.isAccessibilityCategory) }
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        guard inputReady() else { return }

        let pane = try XCTUnwrap(AXDriver.waitForSettled("terminal.navigation.title.pane", timeout: 15))
        XCTAssertTrue(Sched2.isButton(pane), "The pane title isn't a button")
        let session = try XCTUnwrap(AXDriver.find("terminal.navigation.title.session"))
        XCTAssertTrue(Sched2.isButton(session), "The session title isn't a button")
        AppHarness.attachScreenshot("title-\(size?.rawValue ?? "default")", to: self)
        let perCharacter = pane.accessibilityFrame.width / 6
        XCTAssertGreaterThan(perCharacter, 1, "The pane has no usable character width")
        let width = session.accessibilityFrame.width
        XCTAssertGreaterThanOrEqual(
            width, perCharacter * 4 - 1,
            "The session is \(width) pt wide, less than its 4 characters at \(perCharacter) pt"
        )
    }
}
