import UIKit
import XCTest
@testable import VoiceMux

/// The harness's turn (`AppHarness.rotate(to:)`) and keyboard waits (`KeyboardDriver`) do what they say, alone,
/// with a sheet up, and together.
@MainActor
final class RotationKeyboardHelperAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testRotateTurnsTheTerminalOnItsSideAndBack() throws {
        AppHarness.launchSeededSimulatorTerminal()
        let window = try XCTUnwrap(AppHarness.root)

        XCTAssertTrue(AppHarness.rotate(to: .landscapeRight))
        XCTAssertGreaterThan(window.bounds.width, window.bounds.height)
        XCTAssertEqual(window.traitCollection.verticalSizeClass, .compact)
        let key = try XCTUnwrap(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 3), "the toolbar went away")
        XCTAssertTrue(window.bounds.contains(window.convert(key.accessibilityFrame, from: nil)),
                      "the toolbar is off the turned window: \(key.accessibilityFrame)")
        let still = try XCTUnwrap(AppHarness.screenshot())
        XCTAssertGreaterThan(still.size.width, still.size.height, "the still isn't on its side")
        AppHarness.attachScreenshot("rotate-landscape", to: self)

        XCTAssertTrue(AppHarness.rotate(to: .portrait))
        XCTAssertGreaterThan(window.bounds.height, window.bounds.width)
        XCTAssertEqual(window.traitCollection.verticalSizeClass, .regular)
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-key.0", timeout: 3))
    }

    func testTearDownTurnsTheAppUpright() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        let scene = try XCTUnwrap(AppHarness.root?.windowScene)
        XCTAssertTrue(AppHarness.rotate(to: .landscapeLeft))

        AppHarness.tearDown()
        XCTAssertEqual(scene.interfaceOrientation, .portrait, "the next test would start on its side")
    }

    /// A turn asked for without `rotate(to:)`, as a failed or interrupted one leaves the app, is put right too.
    func testTearDownTurnsUprightATurnTheHarnessDidntTrack() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        let scene = try XCTUnwrap(AppHarness.root?.windowScene)
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        XCTAssertTrue(AppHarness.spin(timeout: 5) { scene.interfaceOrientation == .landscapeRight }, "no turn")

        AppHarness.tearDown()
        XCTAssertEqual(scene.interfaceOrientation, .portrait, "the next test would start on its side")
    }

    /// A sheet turns with the app: Settings over the terminal lays out on its side and back.
    func testRotateWithASheetUp() throws {
        AppHarness.launchSeededSimulatorTerminal()
        AppHarness.openSettingsFromTerminal()
        let sheet = try XCTUnwrap(presented(), "no sheet")

        XCTAssertTrue(AppHarness.rotate(to: .landscapeRight))
        XCTAssertGreaterThan(sheet.view.bounds.width, sheet.view.bounds.height, "the sheet stayed upright")
        let form = try XCTUnwrap(AXDriver.waitFor("settings.form", timeout: 3), "Settings went away")
        XCTAssertGreaterThan(form.accessibilityFrame.width, form.accessibilityFrame.height,
                             "the form didn't lay out on its side: \(form.accessibilityFrame)")
        AppHarness.attachScreenshot("rotate-sheet-landscape", to: self)

        XCTAssertTrue(AppHarness.rotate(to: .portrait))
        XCTAssertGreaterThan(sheet.view.bounds.height, sheet.view.bounds.width)
        XCTAssertTrue(presented() === sheet, "the turn closed the sheet")
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 3))
    }

    func testKeyboardShowsAndHides() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        let window = try XCTUnwrap(AppHarness.root)
        let field = addField()

        XCTAssertTrue(field.becomeFirstResponder(), "the field didn't take the focus")
        let frame = try XCTUnwrap(KeyboardDriver.waitForShown())
        XCTAssertGreaterThan(frame.height, 100)
        XCTAssertEqual(frame.maxY, window.bounds.maxY, accuracy: 1, "the keyboard isn't on the window's foot")
        XCTAssertEqual(frame.width, window.bounds.width, accuracy: 1)

        field.resignFirstResponder()
        XCTAssertTrue(KeyboardDriver.waitForHidden())
        XCTAssertNil(KeyboardDriver.frame)
    }

    /// A keyboard of 100 points or less fails the wait, as the hardware keyboard's bar would, and so does one that
    /// never holds still. Its frames are made up: a short input view in process came out with no height, which
    /// reads as no keyboard at all.
    func testAShortOrMovingKeyboardFailsTheWait() {
        let bar = CGRect(x: 0, y: 814, width: 402, height: 60)
        XCTExpectFailure("a 60-point keyboard is not the software keyboard") {
            XCTAssertNil(KeyboardDriver.waitForShown(timeout: 0.3, reading: { bar }))
        }
        var top: CGFloat = 539
        XCTExpectFailure("a keyboard that keeps moving never settles") {
            XCTAssertNil(KeyboardDriver.waitForShown(timeout: 0.3, reading: {
                top += 1
                return CGRect(x: 0, y: top, width: 402, height: 335)
            }))
        }
        let keyboard = CGRect(x: 0, y: 539, width: 402, height: 335)
        XCTAssertEqual(KeyboardDriver.waitForShown(timeout: 1, reading: { keyboard }), keyboard)
    }

    /// The keyboard turns with the app: its frame spans the turned window's foot each way.
    func testKeyboardFollowsARotation() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        let window = try XCTUnwrap(AppHarness.root)
        let field = addField()
        XCTAssertTrue(field.becomeFirstResponder(), "the field didn't take the focus")
        let upright = try XCTUnwrap(KeyboardDriver.waitForShown())

        XCTAssertTrue(AppHarness.rotate(to: .landscapeRight))
        // The pre-turn frame can still be the steady one for a moment: wait for one as wide as the turned window.
        XCTAssertTrue(AppHarness.spin(timeout: 3) { abs((KeyboardDriver.frame?.width ?? 0) - window.bounds.width) < 1 })
        let turned = try XCTUnwrap(KeyboardDriver.waitForShown())
        XCTAssertEqual(turned.width, window.bounds.width, accuracy: 1, "the keyboard didn't turn: \(turned)")
        XCTAssertEqual(turned.maxY, window.bounds.maxY, accuracy: 1)
        XCTAssertLessThan(turned.height, upright.height, "a turned keyboard is shorter")
        AppHarness.attachScreenshot("keyboard-landscape", to: self)

        XCTAssertTrue(AppHarness.rotate(to: .portrait))
        let back = try XCTUnwrap(KeyboardDriver.waitForShown())
        XCTAssertEqual(back.width, upright.width, accuracy: 1)
        XCTAssertEqual(back.height, upright.height, accuracy: 1)
        field.resignFirstResponder()
        XCTAssertTrue(KeyboardDriver.waitForHidden())
    }

    // MARK: - Helpers

    private func addField() -> UITextField {
        let field = UITextField(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        field.borderStyle = .roundedRect
        AppHarness.root?.addSubview(field)
        addTeardownBlock { @MainActor in field.removeFromSuperview() }
        return field
    }

    private func presented() -> UIViewController? {
        var top = AppHarness.root?.rootViewController?.presentedViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
