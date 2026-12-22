import UIKit
import XCTest
@testable import VoiceMux

/// On a server with TPM, check the proposed change, installation and the two ways to finish setup.
@MainActor
final class SetupTmuxPluginAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.rootViewController?.dismiss(animated: false)
            AppHarness.waitForTransitions()
            AppHarness.tearDown()
        }
    }

    func testWithTPMShowsTheLineConfirmsAndFinishes() throws {
        try launchPlugin(focused: false, expecting: "Setup · 5 of 6")
        waitForPrimary("Install plugin")
        let change = AXDriver.find("setup.tmuxPlugin.change")?.accessibilityLabel ?? ""
        XCTAssertTrue(change.contains("set -g @plugin 'brock8503/tmux-voicemux-plugin'"), "read \(change)")
        XCTAssertTrue(change.contains("install_plugins"), "read \(change)")

        try installAndConfirm()
        let result = try XCTUnwrap(AXDriver.waitFor("setup.tmuxPlugin.result", timeout: 5), "no result")
        let installed = result.accessibilityLabel ?? ""
        XCTAssertTrue(installed.contains("Installed."), "read \(installed)")
        waitForPrimary("Continue")
        press("setup.primary")
        XCTAssertNotNil(AXDriver.waitFor("setup.page.done", timeout: 5), "no Done page")
        XCTAssertEqual(AXDriver.find("setup.done.row.tmuxPlugin")?.accessibilityValue, "done")
    }

    func testFocusedWizardFromSettingsShowsInstalledAfterward() throws {
        try launchPlugin(focused: true, expecting: "tmux plugin · 1 of 3")
        waitForPrimary("Next")
        press("setup.primary")
        assertHeader("tmux plugin · 2 of 3")
        waitForPrimary("Install plugin")
        try installAndConfirm()
        waitForPrimary("Next")
        press("setup.primary")
        assertHeader("tmux plugin · 3 of 3")
        waitForPrimary("Done")
        press("setup.primary")
        XCTAssertTrue(AXDriver.waitForAbsence("setup.wizard", timeout: 5), "the wizard stayed up")

        press("library.settings")
        let form = try XCTUnwrap(AXDriver.waitForSettled("settings.form", timeout: 5), "Settings didn't open")
        XCTAssertTrue(isSettingsForm(form), "settings.form isn't a list or its container")
        let row = try XCTUnwrap(pluginRow(in: form), "no tappable Install the plugin row")
        XCTAssertEqual(row.accessibilityValue, "installed")
    }

    private func launchPlugin(focused: Bool, expecting text: String) throws {
        var environment = AppHarness.seededServerEnvironment
        environment[focused ? "VOICEMUX_UI_TEST_SETUP_FOCUSED" : "VOICEMUX_UI_TEST_SETUP_START"] =
            focused ? "tmux" : "tmuxPlugin"
        environment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"] = "tpm"
        AppHarness.launch(environment)
        let title = try XCTUnwrap(AXDriver.waitFor("setup.header", timeout: 10), "no wizard")
        XCTAssertTrue(isHeading(title), "setup.header isn't a text heading")
        XCTAssertTrue(title.accessibilityLabel?.contains(text) == true, "expected \(text)")
    }

    private func isHeading(_ node: NSObject) -> Bool {
        let traits = node.accessibilityTraits
        return !traits.contains(.button) && (traits.contains(.header) || traits.contains(.staticText))
    }

    private func assertHeader(_ text: String, line: UInt = #line) {
        let shown = AppHarness.spin(timeout: 3) {
            guard let title = AXDriver.find("setup.header") else { return false }
            return self.isHeading(title) && title.accessibilityLabel?.contains(text) == true
        }
        XCTAssertTrue(shown, "expected \(text)", line: line)
    }

    private func waitForPrimary(_ label: String, line: UInt = #line) {
        let ready = AppHarness.spin(timeout: 5) {
            guard let button = AXDriver.find("setup.primary") else { return false }
            return Sched2.isButton(button) && button.accessibilityLabel == label
        }
        XCTAssertTrue(ready, "expected primary button \(label)", line: line)
    }

    private func press(_ key: String, line: UInt = #line) {
        Sched2.button(key, line: line)
        XCTAssertTrue(TouchDriver.tap(key), "couldn't press \(key)", line: line)
    }

    /// The popover and sheet can both list the action. Tap only a reachable button after presentation ends.
    private func installAndConfirm() throws {
        press("setup.primary")
        let alert = try XCTUnwrap(AXDriver.alert(timeout: 3), "no confirmation")
        XCTAssertTrue(AppHarness.waitForTransitions())
        let title = "Back Up and Install"
        let action = try XCTUnwrap(alert.actions.first { $0.title == title })
        XCTAssertTrue(action.isEnabled)
        let confirm = "setup.tmuxPlugin.confirm"
        var last = CGRect.null
        let settled = AppHarness.spin(timeout: 3) {
            let copies = AXDriver.findAll { $0 == confirm } + AXDriver.findAllByLabel { $0 == title }
            let button = copies.first { $0.accessibilityTraits.contains(.button) && AXDriver.isHittable($0) }
            let frame = button?.accessibilityFrame ?? .null
            defer { last = frame }
            return !frame.isEmpty && frame == last
        }
        guard settled else { return XCTFail("no settled Back Up and Install button") }
        TouchDriver.tap(at: CGPoint(x: last.midX, y: last.midY))
        XCTAssertTrue(AppHarness.spin(timeout: 3) { AXDriver.alert(timeout: 0) == nil }, "confirmation stayed up")
    }

    /// SwiftUI can put the identifier on a wrapper. Require a non-control covering the list at the same frame.
    private func isSettingsForm(_ form: NSObject) -> Bool {
        if form is UICollectionView || form is UITableView { return true }
        let controls: UIAccessibilityTraits = [.button, .adjustable, .staticText, .link, .image]
        guard !(form is UIControl), form.accessibilityTraits.isDisjoint(with: controls),
              let window = AppHarness.root else { return false }
        let frame = form.accessibilityFrame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        var view = window.hitTest(window.convert(center, from: nil), with: nil)
        while let current = view {
            if current is UICollectionView || current is UITableView {
                let list = current.convert(current.bounds, to: nil)
                return list.insetBy(dx: -1, dy: -1).contains(frame)
                    && frame.insetBy(dx: -1, dy: -1).contains(list)
            }
            view = current.superview
        }
        return false
    }

    /// As in the UI test, drag at the form's leading edge until the whole row is tappable above the home indicator.
    private func pluginRow(in form: NSObject) -> NSObject? {
        guard let window = AppHarness.root else { return nil }
        var unmoved = 0
        for attempt in 0...30 {
            if let row = AXDriver.find("settings.setup.tmux"),
               row.accessibilityFrame.minY >= window.bounds.minY,
               row.accessibilityFrame.maxY <= window.bounds.maxY - 34, AXDriver.isHittable(row) {
                return row
            }
            if attempt == 30 || unmoved == 2 { break }
            let before = formMark(form)
            let frame = form.accessibilityFrame
            let leading = frame.minX + frame.width * 0.03
            TouchDriver.drag(
                from: CGPoint(x: leading, y: frame.minY + frame.height * 0.8),
                to: CGPoint(x: leading, y: frame.minY + frame.height * 0.3), hold: 0.05
            )
            AppHarness.spin(timeout: 0.3)
            unmoved = formMark(form) == before ? unmoved + 1 : 0
        }
        return nil
    }

    private func formMark(_ form: NSObject) -> [String] {
        AXDriver.elements(inside: form).map { "\($0.accessibilityLabel ?? ""):\($0.accessibilityFrame.integral.minY)" }
    }
}
