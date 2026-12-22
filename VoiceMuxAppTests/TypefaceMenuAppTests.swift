import UIKit
import XCTest
@testable import VoiceMux

/// The typeface menu reads as the picker it replaced: its title, then the face in use; a touch opens it on the
/// faces. Replaces VoiceMuxAppUITests' testTypefaceMenuNamesTheFaceInUse.
@MainActor
final class TypefaceMenuAppTests: XCTestCase {
    private static let defaultFace = "JetBrains Mono (default)"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTypefaceMenuNamesTheFaceInUse() {
        AppHarness.launch([:])
        SettingsFormAppSupport.openFromHome(timeout: 3)
        let typeface = "settings.typeface"
        // The menu has no activation point (it reads as infinite), so isTappable's hit test there never passes: a
        // finger goes to its middle, as below, and that is where the hit test is asked.
        let reached = SettingsFormAppSupport.scroll { Self.isTappableAtItsMiddle(typeface) }
        XCTAssertTrue(reached, "Typeface isn't reachable")
        guard let row = SettingsFormAppSupport.row(typeface) else { return XCTFail("no Typeface") }
        XCTAssertTrue(Sched2.isButton(row), "Typeface isn't a button")
        XCTAssertEqual(row.accessibilityLabel, "Typeface, \(Self.defaultFace)")

        // The row's own text of the face is hidden from accessibility; the menu's option is a new element.
        let faces = { AXDriver.findAllByLabel { $0 == Self.defaultFace }.filter { Sched2.isButton($0) }.count }
        let before = faces()
        let frame = row.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { faces() > before }, "the menu didn't open")
    }

    /// isTappable's test at the row's middle: whole on screen, clear of the home indicator, and hit there.
    private static func isTappableAtItsMiddle(_ key: String) -> Bool {
        guard let row = SettingsFormAppSupport.row(key), let window = AppHarness.root else { return false }
        let frame = row.accessibilityFrame
        let inWindow = window.convert(frame, from: nil)
        guard inWindow.minY >= window.bounds.minY, inWindow.maxY <= window.bounds.maxY - 34 else { return false }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        for candidate in AppHarness.touchableWindows {
            let point = candidate.convert(middle, from: nil)
            guard let hit = candidate.accessibilityHitTest(point, event: nil) as? NSObject else { continue }
            return hit === row || AXDriver.elements(inside: row).contains { $0 === hit }
        }
        return false
    }
}
