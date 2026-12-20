import UIKit
import XCTest
@testable import VoiceMux

/// What the terminal puts by the keyboard (was VoiceMuxAppUITests' tests of the same): Settings' solid backdrop
/// under it, and a tall picture's drawer squeezed above it. On the simulated tmux, in process.
@MainActor
final class TerminalKeyboardChromeAppTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            GhosttyKeyboardBackdropExperiment.set(false, in: .standard)
            AppHarness.tearDown()
        }
    }

    /// Settings' solid backdrop experiment covers the terminal under the keyboard, from the keyboard's top to the
    /// screen's bottom edge, only while it is on and the keyboard is up.
    func testTheSolidKeyboardBackdropCoversOnlyWithTheKeyboardUpAndTheExperimentOn() {
        let cover = "terminal.keyboard-backdrop"
        // Off, as it starts: nothing with the keyboard up.
        GhosttyKeyboardBackdropExperiment.set(false, in: .standard)
        AppHarness.launchSeededSimulatorTerminal()
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 3)
        KeyboardAppProbe.show()
        AppHarness.spin(timeout: 1)
        XCTAssertNil(AXDriver.find(cover), "covered with the experiment off")
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 5)

        GhosttyKeyboardBackdropExperiment.set(true, in: .standard)
        AppHarness.launchSeededSimulatorTerminal()
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 3)
        AppHarness.spin(timeout: 1)
        XCTAssertNil(AXDriver.find(cover), "covered with the keyboard down")

        KeyboardAppProbe.show()
        XCTAssertNotNil(AXDriver.waitFor(cover, timeout: 3), "not covered with the keyboard up and the experiment on")
        AppHarness.spin(timeout: 1)
        guard let frame = AXDriver.find(cover)?.accessibilityFrame, let keyboard = KeyboardAppProbe.frame,
              let screen = AppHarness.root?.bounds, let toolbar = LayoutAppProbe.frame("terminal.toolbar-key.0")
        else { return XCTFail("no cover, keyboard or toolbar") }
        XCTAssertEqual(frame.maxY, screen.maxY, accuracy: 1, "the cover doesn't reach the screen's bottom: \(frame)")
        XCTAssertGreaterThanOrEqual(frame.minY, toolbar.maxY - 1, "the cover is over the toolbar: \(frame) \(toolbar)")
        // The UI test's keyboard element starts at its keys, `keyboardFrameOffset` below the keyboard's top.
        let keys = keyboard.minY + ComposerLayoutChecker.keyboardFrameOffset(
            systemMajorVersion: LayoutAppProbe.systemMajorVersion, screen: screen
        )
        XCTAssertLessThanOrEqual(frame.minY, keys, "the cover starts below the keys: \(frame) \(keyboard)")
        AppHarness.attachScreenshot("keyboard-backdrop-on", to: self)

        TouchDriver.tap("terminal.keyboard")
        XCTAssertTrue(AXDriver.waitForAbsence(cover, timeout: 3), "still covered with the keyboard down")
    }

    /// With the keyboard up the image drawer is squeezed above it. A tall picture spans the drawer's width, its top
    /// first, to scroll for the rest, with no zoom hint; the header keeps its two lines and its buttons.
    func testATallPictureFillsTheWidthOfADrawerTheKeyboardSquishes() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
            "VOICEMUX_UI_TEST_TMUX_PICTURE": "23",
            "VOICEMUX_UI_TEST_TMUX_PICTURE_TALL": "1"
        ])
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 10), "no terminal screen")
        AppHarness.spin(timeout: 3)
        if !KeyboardAppProbe.waitForUp(timeout: 2) { TouchDriver.tap("terminal.keyboard") }
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 8), "the keyboard isn't up")

        TouchDriver.tap(at: CGPoint(x: 50, y: 176))
        XCTAssertNotNil(AXDriver.waitFor("terminal.imagePreview", timeout: 5), "the picture didn't preview")
        AppHarness.spin(timeout: 1.5)
        AppHarness.attachScreenshot("tall-picture-squished", to: self)
        XCTAssertTrue(KeyboardAppProbe.isUp, "the keyboard went down")

        guard let picture = AXDriver.waitFor("terminal.imagePreview.picture", timeout: 3)?.accessibilityFrame,
              let preview = LayoutAppProbe.frame("terminal.imagePreview"),
              let keyboardTop = KeyboardAppProbe.frame?.minY
        else { return XCTFail("no picture, drawer or keyboard") }
        LayoutAppProbe.assertTrait("terminal.imagePreview.picture", .image, "an image")
        LayoutAppProbe.assertTrait("terminal.imagePreview.expand", .button, "a button")
        XCTAssertGreaterThanOrEqual(picture.width, preview.width * 0.9,
            "the picture doesn't span the drawer: \(picture) in \(preview)")
        XCTAssertLessThan(picture.minY + 40, keyboardTop, "the picture's top isn't above the keyboard: \(picture)")
        XCTAssertGreaterThan(picture.maxY, keyboardTop, "the rest of the picture isn't below, to scroll to: \(picture)")
        XCTAssertTrue(
            AXDriver.findAllByLabel { $0 == "Pinch or double tap to zoom" }.isEmpty, "the hint takes the picture's room"
        )
        let title = AXDriver.find("terminal.imagePreview.title")?.accessibilityLabel ?? ""
        XCTAssertTrue(title.contains("8 \u{00D7} 40 \u{00B7} ui-test"), "the header lost its second line: \(title)")
        XCTAssertGreaterThan(
            LayoutAppProbe.frame("terminal.imagePreview.expand")?.height ?? 0, 32, "the buttons lost their size"
        )
    }
}
