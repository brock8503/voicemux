import XCTest
import CoreGraphics
import GhosttyKit
@testable import VoiceMux

final class GhosttySurfaceMouseEventTests: XCTestCase {
    func testMouseButtonEventPreservesCValues() {
        let event = GhosttySurfaceMouseButtonEvent(
            state: .press,
            button: .right,
            mods: [.alt, .ctrl]
        )

        event.withCValues { state, button, mods in
            XCTAssertEqual(state, GHOSTTY_MOUSE_PRESS)
            XCTAssertEqual(button, GHOSTTY_MOUSE_RIGHT)
            XCTAssertEqual(mods.rawValue, GhosttySurfaceKeyEvent.Mods([.alt, .ctrl]).rawValue)
        }
    }

    func testMouseScrollModsEncodePrecisionAndMomentum() {
        let mods = GhosttySurfaceMouseScrollMods(
            precision: true,
            momentum: .changed
        )

        XCTAssertTrue(mods.precision)
        XCTAssertEqual(mods.momentum, .changed)
        XCTAssertEqual(mods.rawValue, 0b0000_0111)
    }

    func testMouseScrollModsRoundTripRawValue() {
        let mods = GhosttySurfaceMouseScrollMods(rawValue: 0b0000_1001)

        XCTAssertTrue(mods.precision)
        XCTAssertEqual(mods.momentum, .ended)
    }

    func testTapGestureActivatesInputOnlyWhenMouseIsNotCaptured() {
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(
                forLocalPoint: CGPoint(x: 10, y: 20),
                mouseCaptured: false
            ),
            [.activateInput]
        )
    }

    /// A tap on a pane that isn't focused only focuses it, keyboard aside, unless its program reads the
    /// mouse: then it is a click there too, as tmux's own client makes it.
    func testTapGestureOnAnUnfocusedPaneFocusesItAndClicksWhenMouseIsCaptured() {
        let point = CGPoint(x: 10, y: 20)

        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: false, showsKeyboard: false),
            [.focusPane]
        )
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: true, showsKeyboard: false),
            [
                .focusPane,
                .mousePosition(point),
                .mouseButton(.init(state: .press, button: .left)),
                .mouseButton(.init(state: .release, button: .left)),
            ]
        )
    }

    func testTapGestureActivatesInputAndEmitsMouseClickWhenMouseIsCaptured() {
        let point = CGPoint(x: 10, y: 20)

        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(
                forLocalPoint: point,
                mouseCaptured: true
            ),
            [
                .activateInput,
                .mousePosition(point),
                .mouseButton(.init(state: .press, button: .left)),
                .mouseButton(.init(state: .release, button: .left)),
            ]
        )
    }

    /// A tap on an inline image opens it: no focus, no keyboard and no click reaches the program, even
    /// one that reads the mouse, and even on a pane the overview isn't focused on.
    func testTapGestureOnAnImageOnlyOpensIt() throws {
        let image = try XCTUnwrap(GhosttyTerminalImage(width: 1, height: 1, rgba: Data([1, 2, 3, 255])))
        let point = CGPoint(x: 10, y: 20)

        for mouseCaptured in [false, true] {
            for showsKeyboard in [false, true] {
                XCTAssertEqual(
                    GhosttySurfaceTapGesture.actions(
                        forLocalPoint: point,
                        mouseCaptured: mouseCaptured,
                        showsKeyboard: showsKeyboard,
                        image: image
                    ),
                    [.openImage(image)]
                )
            }
        }
    }

    func testTapGestureMissingAnImageKeepsTheUsualActions() {
        let point = CGPoint(x: 10, y: 20)

        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: false, image: nil),
            [.activateInput]
        )
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: true, showsKeyboard: false, image: nil),
            [
                .focusPane,
                .mousePosition(point),
                .mouseButton(.init(state: .press, button: .left)),
                .mouseButton(.init(state: .release, button: .left)),
            ]
        )
    }

    /// A tap on a printed path opens its preview, keyboard down; a program reading the mouse gets its click
    /// instead, and in the overview a tap on another pane only selects it.
    func testTapGestureOnAPathOpensItsPreview() throws {
        let point = CGPoint(x: 10, y: 20)
        let preview = try XCTUnwrap(TerminalPreviewCandidate(selection: "src/main.swift"))

        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: false, preview: preview),
            [.focusPane, .openPreview(preview)]
        )
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: true, preview: preview).first,
            .activateInput
        )
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(
                forLocalPoint: point, mouseCaptured: false, showsKeyboard: false, preview: preview
            ),
            [.focusPane]
        )
    }
}
