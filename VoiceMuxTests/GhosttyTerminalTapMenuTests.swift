import UIKit
import XCTest

@testable import VoiceMux

/// A short tap in the terminal shows its edit menu while the keyboard is up (the user's pick, 2026-12-13): Paste
/// and Select with text on the clipboard, Select alone without. Every other tap does what it did.
@MainActor
final class GhosttyTerminalTapMenuTests: XCTestCase {
    private let point = CGPoint(x: 40, y: 80)
    private let click: [GhosttySurfaceTapGesture.Action] = [
        .mousePosition(CGPoint(x: 40, y: 80)),
        .mouseButton(.init(state: .press, button: .left)),
        .mouseButton(.init(state: .release, button: .left))
    ]

    private func shows(
        keyboardUp: Bool, mouseCaptured: Bool = false, showsKeyboard: Bool = true,
        image: GhosttyTerminalImage? = nil, preview: TerminalPreviewCandidate? = nil
    ) -> Bool {
        GhosttySurfaceTapGesture.showsEditMenu(
            mouseCaptured: mouseCaptured, showsKeyboard: showsKeyboard, keyboardUp: keyboardUp,
            image: image, preview: preview
        )
    }

    func testATapWithTheKeyboardUpShowsTheMenu() {
        XCTAssertTrue(shows(keyboardUp: true))
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: false), [.activateInput],
            "the tap still focuses the pane, as before"
        )
    }

    func testATapWithTheKeyboardDownOnlyBringsItUp() {
        XCTAssertFalse(shows(keyboardUp: false))
    }

    func testATapOnAProgramReadingTheMouseStaysAClick() {
        XCTAssertFalse(shows(keyboardUp: true, mouseCaptured: true))
        XCTAssertEqual(
            GhosttySurfaceTapGesture.actions(forLocalPoint: point, mouseCaptured: true), [.activateInput] + click
        )
    }

    func testATapOnAnotherPaneInTheOverviewOnlyFocusesIt() {
        XCTAssertFalse(shows(keyboardUp: true, showsKeyboard: false))
    }

    func testATapOnAPathOrPictureOpensItInstead() throws {
        let candidate = try XCTUnwrap(TerminalPreviewCandidate(selection: "src/main.swift"))
        XCTAssertFalse(shows(keyboardUp: true, preview: candidate))
        let image = try XCTUnwrap(GhosttyTerminalImage(width: 1, height: 1, rgba: Data([1, 2, 3, 255])))
        XCTAssertFalse(shows(keyboardUp: true, image: image))
    }

    func testTheMenuHoldsPasteOnlyWithTextToPaste() {
        XCTAssertEqual(GhosttyTerminalTapMenu.items(hasStrings: true), [.paste, .select])
        XCTAssertEqual(GhosttyTerminalTapMenu.items(hasStrings: false), [.select])
    }

    func testTheMenuOffersWhatTheClipboardHolds() throws {
        let menu = GhosttyTerminalTapMenu()
        menu.hasStrings = { false }
        let interaction = menu.interaction
        let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
        let empty = try XCTUnwrap(menu.editMenuInteraction(interaction, menuFor: configuration, suggestedActions: []))
        XCTAssertEqual(empty.children.map(\.title), ["Select"])
        menu.hasStrings = { true }
        let full = try XCTUnwrap(menu.editMenuInteraction(interaction, menuFor: configuration, suggestedActions: []))
        XCTAssertEqual(full.children.map(\.title), ["Paste", "Select"])
    }

    func testATapWhileTheMenuShowsOnlyDismissesIt() {
        let menu = GhosttyTerminalTapMenu()
        let start = ContinuousClock.now
        XCTAssertFalse(menu.consumesTap(at: start), "no menu up: the tap is the terminal's")
        menu.menuDidPresent()
        XCTAssertTrue(menu.consumesTap(at: start), "the tap that dismisses the menu does nothing else")
        menu.menuDidDismiss(at: start)
        XCTAssertTrue(menu.consumesTap(at: start + .milliseconds(200)), "the tap that took the menu away ends after it")
        XCTAssertFalse(menu.consumesTap(at: start + GhosttyTerminalTapMenu.dismissingTapWindow + .milliseconds(1)))
    }
}
