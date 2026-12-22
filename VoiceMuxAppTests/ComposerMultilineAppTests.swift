import UIKit
import XCTest
@testable import VoiceMux

/// A wrapping draft grows upward without narrowing the editor, displacing the buttons or losing the keyboard.
@MainActor
final class ComposerMultilineAppTests: XCTestCase {
    private typealias Composer = ComposerAppSteps

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testComposerMultilineKeepsWidthAndKeyboardStable() throws {
        KeyboardAppProbe.install()
        guard try openTerminal() else { return }
        let terminal = try marker("terminal.screen", timeout: 5)
        if KeyboardAppProbe.isUp {
            _ = try XCTUnwrap(Sched2.button("terminal.keyboard", timeout: 5))
            XCTAssertTrue(TouchDriver.tap("terminal.keyboard"))
            XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 5))
        }
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "keyboard up before opening the composer")
        _ = try XCTUnwrap(Sched2.button("terminal.composer.toggle", timeout: 5))
        XCTAssertTrue(TouchDriver.tap("terminal.composer.toggle"))
        let editor = try XCTUnwrap(Sched2.textView(Composer.field, timeout: 3))
        XCTAssertTrue(TouchDriver.tap(Composer.field))
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 3), "no visible software keyboard")
        XCTAssertTrue(editor.isFirstResponder)
        let initialWidth = try XCTUnwrap(AXDriver.find(Composer.field)).accessibilityFrame.width

        // Exercise the first key separately, before sending the rest of the draft. Each type checks that the
        // software keyboard belongs to the composer and the field is still first responder.
        let initialText = "Explain why this composer keeps its width"
        Composer.type(String(initialText.prefix(1)))
        XCTAssertEqual(Composer.text, "E", "the composer didn't take the first key")
        Composer.type(String(initialText.dropFirst()))
        XCTAssertEqual(Composer.text, initialText)
        let bounds = try marker("terminal.composer.bounds", timeout: 3)
        let before = bounds.accessibilityFrame.width
        XCTAssertGreaterThan(before, terminal.accessibilityFrame.width * 0.55, "composer shrink-wrapped its content")

        let extra = " and explain why the composer keeps the same width while its text wraps across multiple lines"
        Composer.type(extra)
        XCTAssertEqual(Composer.text, initialText + extra)
        let field = try XCTUnwrap(AXDriver.waitForSettled(Composer.field, timeout: 3)).accessibilityFrame
        let wrapped = try marker("terminal.composer.bounds", timeout: 0).accessibilityFrame
        XCTAssertGreaterThan(field.height, 40, "the draft didn't wrap")
        XCTAssertEqual(wrapped.width, before, accuracy: 1, "wrapping changed the composer's width")
        XCTAssertGreaterThan(field.width, wrapped.width * 0.88, "the editor sits between controls")
        XCTAssertEqual(field.width, initialWidth, accuracy: 1, "the editor narrowed as the text wrapped")
        try checkButtons(below: field)
        AppHarness.attachScreenshot("composer-multiline-width-stable", to: self)

        XCTAssertNotNil(KeyboardAppProbe.frame, "keyboard gone after wrapping")
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 1))
        XCTAssertTrue(editor.isFirstResponder)
        AppHarness.attachScreenshot("composer-multiline-keyboard-stable", to: self)
    }

    private func openTerminal() throws -> Bool {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        _ = try XCTUnwrap(Sched2.button("terminal.toolbar-key.0", timeout: 15))
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil { return true }
            let failed = Sched2.hasTrait("terminal.status.failed", .staticText)
            if failed {
                XCTFail("Terminal failed before input became ready")
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        recordTimeout(since: started)
        XCTFail("Terminal input wasn't ready within 10 seconds")
        return false
    }

    // Late input is useful evidence on a slow simulator, but the launch has already failed.
    private func recordTimeout(since started: Date) {
        let ready = Sched2.hasTrait("terminal.status.ready", .staticText)
        let deadline = Date().addingTimeInterval(30)
        var arrival = "never"
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil {
                arrival = String(Date().timeIntervalSince(started))
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        var lines = ["statusReady=\(ready) late=\(arrival)"]
        for event in RedrawAppProbe.keptEvents() { lines.append("\(event.number) \(event.name)") }
        let log = XCTAttachment(string: lines.joined(separator: "\n"))
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
    }

    private func marker(_ key: String, timeout: TimeInterval) throws -> NSObject {
        let element = try XCTUnwrap(AXDriver.waitFor(key, timeout: timeout))
        XCTAssertTrue(element.isAccessibilityElement && !(element is UIControl) && !(element is UITextInput))
        let roles: UIAccessibilityTraits = [.button, .adjustable, .link, .staticText, .image, .searchField]
        XCTAssertTrue(element.accessibilityTraits.isDisjoint(with: roles))
        XCTAssertEqual(element.accessibilityLabel, key == "terminal.screen" ? "Terminal" : "Composer")
        return element
    }

    private func checkButtons(below field: CGRect) throws {
        let attach = try XCTUnwrap(Sched2.button("terminal.composer.attachments"))
        let mic = try XCTUnwrap(Sched2.button("terminal.composer.mic"))
        let send = try XCTUnwrap(Sched2.button("terminal.composer.send"))
        XCTAssertEqual(attach.accessibilityLabel, "Add attachment")
        XCTAssertLessThanOrEqual(field.maxY, attach.accessibilityFrame.minY)
        XCTAssertEqual(attach.accessibilityFrame.midY, mic.accessibilityFrame.midY, accuracy: 1)
        XCTAssertEqual(mic.accessibilityFrame.midY, send.accessibilityFrame.midY, accuracy: 1)
        XCTAssertLessThan(attach.accessibilityFrame.maxX, mic.accessibilityFrame.minX)
    }
}
