import UIKit
import XCTest
@testable import VoiceMux

/// Settings' Toolbar & Composer: edit slots, add one, swipe to delete it, then reset to defaults.
@MainActor
final class ToolbarKeysSettingsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testSettingsConfigureAndResetToolbarKeys() throws {
        AppHarness.launch([:])
        Sched2.openSettingsFromHome()
        let link = try revealButton("settings.toolbar-keys", in: "settings.form")
        XCTAssertEqual(link.accessibilityValue, "Control, Escape, Alt, Shift, Tab, Shell History")
        AppHarness.attachScreenshot("settings-toolbar-keys-row-default", to: self)
        XCTAssertTrue(TouchDriver.tap("settings.toolbar-keys"))
        XCTAssertNotNil(AXDriver.navigationBar("Toolbar & Composer", timeout: 2))
        try checkDefaults()
        AppHarness.attachScreenshot("settings-toolbar-keys-default", to: self)

        try pick("Page Down", forSlot: 0)
        try pick("Page Down", forSlot: 1)
        try pick("Home", forSlot: 2)
        AppHarness.attachScreenshot("settings-toolbar-keys-customized", to: self)

        try press("settings.toolbar-keys.add")
        _ = try XCTUnwrap(Sched2.button("settings.toolbar-keys.add.shift", timeout: 2))
        XCTAssertTrue(TouchDriver.tap("settings.toolbar-keys.add.shift"))
        let added = "settings.toolbar-keys.slot.6"
        try checkSlot(6, value: "Shift")
        _ = try revealButton(added)
        XCTAssertTrue(TouchDriver.swipe(added, from: 0.9, to: 0.5))
        _ = try XCTUnwrap(Sched2.button("Delete", timeout: 2))
        XCTAssertTrue(TouchDriver.tap("Delete"))
        XCTAssertTrue(AXDriver.waitForAbsence(added, timeout: 1), "The seventh key stayed")

        let reset = "settings.toolbar-keys.reset"
        try press(reset)
        XCTAssertTrue(AXDriver.waitForAbsence(reset, timeout: 2), "Reset to Defaults stayed")
        _ = try revealButton("settings.toolbar-keys.slot.0", upward: false)
        try checkDefaults()
        AppHarness.attachScreenshot("settings-toolbar-keys-reset", to: self)
    }

    private func checkDefaults() throws {
        try checkSlot(0, value: "Control")
        try checkSlot(1, value: "Escape")
        try checkSlot(2, value: "Alt")
    }

    private func checkSlot(_ index: Int, value: String) throws {
        let key = "settings.toolbar-keys.slot.\(index)"
        AppHarness.waitForTransitions()
        let slot = try XCTUnwrap(Sched2.button(key, timeout: 2))
        XCTAssertEqual(slot.accessibilityValue, value, "Key \(index + 1)")
    }

    private func pick(_ title: String, forSlot index: Int) throws {
        try press("settings.toolbar-keys.slot.\(index)")
        let bar = try XCTUnwrap(AXDriver.navigationBar("Key \(index + 1)", timeout: 2))
        AppHarness.waitForTransitions()
        if index == 0 { AppHarness.attachScreenshot("settings-toolbar-keys-picker", to: self) }
        let list = try XCTUnwrap(pushedList(under: bar))
        for _ in 0..<3 where option(title, in: list) == nil {
            drag(list, upward: true)
            // A tap during deceleration just stops the scroll and leaves the picker open.
            let settled = AppHarness.spin(timeout: 3) { !list.isDragging && !list.isDecelerating }
            XCTAssertTrue(settled, "Key \(index + 1) list is still scrolling")
        }
        let button = try XCTUnwrap(option(title, in: list), "No hittable \(title) button in Key \(index + 1)")
        let frame = button.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertNotNil(AXDriver.navigationBar("Toolbar & Composer", timeout: 3), "\(title) didn't close the picker")
        try checkSlot(index, value: title)
    }

    // Settings stays in the window behind the push. Resolve the collection under the new bar, not the largest one.
    private func pushedList(under bar: UINavigationBar) -> UICollectionView? {
        guard let window = AppHarness.root else { return nil }
        let frame = bar.convert(bar.bounds, to: window)
        var view = window.hitTest(CGPoint(x: frame.midX, y: frame.maxY + 40), with: nil)
        while let current = view {
            if let list = current as? UICollectionView { return list }
            view = current.superview
        }
        return nil
    }

    private func option(_ title: String, in list: UICollectionView) -> NSObject? {
        let visible = list.convert(list.bounds.inset(by: list.adjustedContentInset), to: nil)
        return AXDriver.elements(inside: list).first {
            $0.accessibilityLabel == title && Sched2.isButton($0) && AXDriver.isHittable($0)
                && visible.contains($0.accessibilityFrame)
        }
    }

    private func press(_ key: String) throws {
        _ = try revealButton(key)
        XCTAssertTrue(TouchDriver.tap(key), "Could not tap \(key)")
    }

    private func revealButton(
        _ key: String, in form: String = "settings.toolbar-keys.form", upward: Bool = true
    ) throws -> NSObject {
        AppHarness.waitForTransitions()
        let list = try XCTUnwrap(AXDriver.waitFor(form, timeout: 3))
        for _ in 0..<12 {
            if let row = AXDriver.find(key), AXDriver.isHittable(row) { break }
            drag(list, upward: upward)
        }
        let row = try XCTUnwrap(AXDriver.find(key), "No \(key) in \(form)")
        XCTAssertTrue(AXDriver.isHittable(row), "\(key) isn't hittable")
        XCTAssertTrue(Sched2.isButton(row), "\(key) isn't a button")
        return row
    }

    private func drag(_ list: NSObject, upward: Bool) {
        let frame = list.accessibilityFrame
        let top = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        let bottom = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.8)
        TouchDriver.drag(from: upward ? bottom : top, to: upward ? top : bottom)
        AppHarness.spin(timeout: 0.3)
    }
}
