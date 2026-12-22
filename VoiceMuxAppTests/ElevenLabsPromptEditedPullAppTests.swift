import UIKit
import XCTest
@testable import VoiceMux

/// Pulling Settings over the terminal with an edited Agent Prompt saves the edit before the sheet closes.
@MainActor
final class ElevenLabsPromptEditedPullAppTests: XCTestCase {
    private let promptRow = "elevenlabs.settings.prompt"
    private let prompt = "elevenlabs.prompt.text"
    private let greeting = "elevenlabs.prompt.firstMessage"
    private let formID = "settings.form"

    func testPullingSettingsDownWithAnEditSavesAndClosesIt() throws {
        let key = AgentCheckInSettingsRow.isEnabledKey
        let domain = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let previous = UserDefaults.standard.persistentDomain(forName: domain)?[key]
        KeyboardAppProbe.install()
        // Launch to Home so Resume is a physical touch, not AgentAppLaunch's accessibility activation.
        AgentAppLaunch.launch(script: "echo", opensTerminal: false, environment: [
            "VOICEMUX_UI_TEST_INPUT_READY": "1",
            "VOICEMUX_UI_TEST_ELEVENLABS_KEY": "saved",
            "VOICEMUX_UI_TEST_ELEVENLABS_AGENT": "ok"
        ])
        defer {
            AppHarness.root?.endEditing(true)
            AgentAppLaunch.tearDown()
            UserDefaults.standard.set(previous, forKey: key)
        }
        _ = try XCTUnwrap(ElevenLabsAccess.shared.keyStore as? InMemoryElevenLabsKeyStore)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        guard terminalReady() else { return }

        let first = try openPromptFromTerminal()
        XCTAssertEqual(first.text, "Ready. Which session?", "the launch didn't start with a fresh agent")
        try edit(first)
        try pullSettings()
        XCTAssertTrue(AXDriver.waitForAbsence(prompt, timeout: 10), "the page is still there")
        XCTAssertTrue(AXDriver.waitForAbsence(formID, timeout: 5), "Settings didn't close")
        AppHarness.waitForTransitions()
        let reopened = try openPromptFromTerminal()
        XCTAssertEqual(reopened.text, "Ready. Which session? Go.", "the pull didn't save")
    }

    private func terminalReady() -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < 10 {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            if Sched2.hasTrait("terminal.status.failed", .staticText) {
                XCTFail("The terminal failed before input was ready")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        // A late marker is diagnostic only. Do not attach raw terminal logs or event fields.
        let statusReady = Sched2.hasTrait("terminal.status.ready", .staticText)
        let end = Date().addingTimeInterval(30)
        var late = "never"
        while Date() < end {
            if AXDriver.find("terminal.input.ready") != nil {
                late = String(Date().timeIntervalSince(start))
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let times = "statusReady=\(statusReady) late=\(late)"
        let events = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }
        let log = XCTAttachment(string: ([times] + events).joined(separator: "\n"))
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
        XCTFail("Terminal input wasn't ready in 10 seconds")
        return false
    }

    private func openPromptFromTerminal() throws -> UITextView {
        try tapButton("terminal.navigation", timeout: 20)
        let back = "terminal.navigation.back"
        while let button = AXDriver.waitFor(back, timeout: 1) {
            XCTAssertTrue(Sched2.isButton(button))
            guard TouchDriver.tap(back) else { throw NavigationFailure.back }
        }
        try tapButton("terminal.navigation.settings", timeout: 2)
        _ = try XCTUnwrap(AXDriver.waitFor(formID, timeout: 5), "Settings didn't open")
        AppHarness.waitForTransitions()
        let window = try XCTUnwrap(AppHarness.root)
        let form = try XCTUnwrap(settingsForm(in: window), "not a Settings list")
        let row = try XCTUnwrap(revealPrompt(in: form, window: window), "no tappable Agent Prompt row")
        XCTAssertTrue(Sched2.isButton(row) && AXDriver.isEnabled(row))
        XCTAssertTrue(TouchDriver.tap(promptRow))
        _ = try XCTUnwrap(AXDriver.waitFor(prompt, timeout: 10), "the prompt didn't load")
        XCTAssertTrue(AXDriver.textInput(prompt) is UITextView)
        AppHarness.waitForTransitions()
        _ = try XCTUnwrap(AXDriver.waitForSettled(greeting, timeout: 5))
        // The vertical-axis TextField is backed by an editable UITextView.
        let input = try XCTUnwrap(AXDriver.textInput(greeting) as? UITextView)
        XCTAssertTrue(input.isEditable)
        return input
    }

    private enum NavigationFailure: Error { case back }

    private func tapButton(_ key: String, timeout: TimeInterval) throws {
        _ = try XCTUnwrap(Sched2.button(key, timeout: timeout))
        XCTAssertTrue(TouchDriver.tap(key))
    }

    private typealias Form = (element: NSObject, list: UIScrollView)

    private func settingsForm(in window: UIWindow) -> Form? {
        let matches = AXDriver.findAll { $0 == formID }
        if let collection = matches.compactMap({ $0 as? UICollectionView }).first { return (collection, collection) }
        if let table = matches.compactMap({ $0 as? UITableView }).first { return (table, table) }
        // The identifier can also belong to the other-element wrapper around the actual list.
        let roles: UIAccessibilityTraits = [.button, .image, .link, .staticText, .searchField, .adjustable]
        for wrapper in matches where wrapper.accessibilityTraits.isDisjoint(with: roles) {
            guard !(wrapper is UIControl || wrapper is UITextInput) else { continue }
            let rect = window.convert(wrapper.accessibilityFrame, from: nil)
            var view = window.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil)
            while let hit = view {
                if let list = hit as? UICollectionView { return (wrapper, list) }
                if let list = hit as? UITableView { return (wrapper, list) }
                view = hit.superview
            }
        }
        return nil
    }

    private func revealPrompt(in form: Form, window: UIWindow) -> NSObject? {
        var unmoved = 0
        for step in 0...30 {
            if let row = AXDriver.find(promptRow) {
                let rect = window.convert(row.accessibilityFrame, from: nil)
                if rect.minY >= window.bounds.minY, rect.maxY <= window.bounds.maxY - 34,
                   AXDriver.isHittable(row) { return row }
            }
            if step == 30 || unmoved == 2 { break }
            let before = mark(form.list)
            let frame = form.element.accessibilityFrame
            let edge = frame.minX + 0.03 * frame.width
            let bottom = CGPoint(x: edge, y: frame.minY + 0.8 * frame.height)
            let top = CGPoint(x: edge, y: frame.minY + 0.3 * frame.height)
            FingerAppDriver.drag(from: bottom, to: top, press: 0.05, duration: 0.55, hold: 0.15)
            let idle = AppHarness.spin(timeout: 3) {
                !form.list.isTracking && !form.list.isDragging && !form.list.isDecelerating
            }
            guard idle else { return nil }
            unmoved = mark(form.list) == before ? unmoved + 1 : 0
        }
        return nil
    }

    private func mark(_ list: UIScrollView) -> [String] {
        let cells: [UIView]
        if let collection = list as? UICollectionView {
            cells = collection.visibleCells
        } else {
            cells = (list as? UITableView)?.visibleCells ?? []
        }
        guard let row = cells.min(by: { $0.frame.minY < $1.frame.minY }) else { return [] }
        let texts = AXDriver.elements(inside: list).filter { $0.accessibilityTraits.contains(.staticText) }
        let position = Int(row.convert(row.bounds, to: nil).minY)
        return [row.accessibilityIdentifier ?? "", row.accessibilityLabel ?? "", String(position),
                texts.first?.accessibilityLabel ?? "", texts.last?.accessibilityLabel ?? ""]
    }

    private func edit(_ input: UITextView) throws {
        let frame = try XCTUnwrap(AXDriver.find(greeting)).accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.minX + 0.97 * frame.width, y: frame.midY))
        _ = try XCTUnwrap(KeyboardDriver.waitForShown(timeout: 3))
        guard KeyboardAppProbe.isUp, input.isFirstResponder else {
            return XCTFail("the first message didn't take the keyboard")
        }
        for character in " Go." {
            input.insertText(String(character))
            AppHarness.spin(timeout: 0.05)
        }
        XCTAssertEqual(input.text, "Ready. Which session? Go.")
        XCTAssertTrue(KeyboardAppProbe.isUp && input.isFirstResponder)
    }

    private func pullSettings() throws {
        AppHarness.waitForTransitions()
        let window = try XCTUnwrap(AppHarness.root)
        var sheet = try XCTUnwrap(window.rootViewController?.presentedViewController, "no Settings sheet")
        while let next = sheet.presentedViewController, !next.isBeingDismissed { sheet = next }
        let bar = try XCTUnwrap(firstBar(in: sheet.view), "no sheet navigation bar")
        var previous = CGRect.null
        let stable = AppHarness.spin(timeout: 3) {
            let frame = bar.convert(bar.bounds, to: nil)
            if !frame.isEmpty, frame == previous { return true }
            previous = frame
            AppHarness.spin(timeout: 0.1)
            return false
        }
        guard stable else { return XCTFail("sheet bar didn't settle") }
        let bounds = window.convert(window.bounds, to: nil as UIWindow?)
        let target = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.95)
        FingerAppDriver.drag(from: CGPoint(x: previous.midX, y: previous.midY), to: target, press: 0.1)
    }

    private func firstBar(in view: UIView) -> UINavigationBar? {
        guard !view.isHidden, view.alpha > 0, view.window != nil else { return nil }
        if let bar = view as? UINavigationBar { return bar }
        for child in view.subviews {
            if let bar = firstBar(in: child) { return bar }
        }
        return nil
    }
}
