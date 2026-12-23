import UIKit
import XCTest
@testable import VoiceMux

/// The Name field's caret uses the theme accent, not system blue. Latte is too close to tell apart;
/// Dracula and Mocha are distinct. Check the drawn insertion point, not the field's configured tint.
@MainActor
final class FieldCaretAccentAppTests: XCTestCase {
    private let nameID = "connection.name"

    func testAFieldsCaretIsTheThemesAccent() {
        for (theme, accent) in [("dracula", [0xBD, 0x93, 0xF9]), ("voicemuxDark", [0x89, 0xB4, 0xFA])] {
            checkCaret(theme, accent: accent)
        }
    }

    private func checkCaret(_ theme: String, accent: [Int]) {
        AppHarness.launch(["VOICEMUX_UI_TEST_THEME": theme])
        defer {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
        let add = "library.empty.add-server"
        guard let window = AppHarness.root, let button = AXDriver.waitFor(add, timeout: 5),
              button.accessibilityTraits.contains(.button), TouchDriver.tap(add) else {
            return XCTFail("\(theme): no Add Server button")
        }
        guard AXDriver.waitFor(nameID, timeout: 2) != nil,
              let field = AXDriver.textInput(nameID) as? UITextField,
              field.window === window, TouchDriver.tap(nameID), KeyboardDriver.waitForShown() != nil,
              field.isFirstResponder, field.isEnabled, (field.text ?? "").isEmpty else {
            return XCTFail("\(theme): Name did not acquire the software keyboard while empty")
        }
        field.insertText("x")
        guard insertion(in: field) != nil else { return XCTFail("\(theme): missing edit or collapsed end") }
        sample(theme, accent: accent, field: field, window: window)
    }

    private func insertion(in field: UITextField) -> UITextPosition? {
        guard field.isFirstResponder, field.text == "x", let selection = field.selectedTextRange,
              selection.isEmpty, field.compare(selection.end, to: field.endOfDocument) == .orderedSame else {
            return nil
        }
        return selection.end
    }

    private struct Geometry: Equatable {
        let field: CGRect
        let caret: CGRect
        let scale: CGFloat
    }

    private func geometry(_ field: UITextField, window: UIWindow) -> Geometry? {
        guard AppHarness.root === window, !window.isHidden, field.window === window,
              AXDriver.textInput(nameID) === field, let element = AXDriver.find(nameID),
              let position = insertion(in: field), let keyboard = KeyboardDriver.frame, keyboard.height > 100 else {
            return nil
        }
        let frame = window.convert(element.accessibilityFrame, from: window.screen.coordinateSpace)
        let rect = field.convert(field.caretRect(for: position), to: window)
        // ScreenshotPixels intersects out-of-bounds crops; neither crop may be partial.
        guard window.bounds.origin == .zero, window.bounds.contains(frame), !keyboard.intersects(rect),
              field.convert(field.bounds, to: window).contains(rect), frame.contains(rect), !rect.isEmpty else {
            return nil
        }
        var current: UIView? = field
        while let view = current {
            if view.isHidden || view.alpha <= 0 { return nil }
            if view.clipsToBounds && !view.convert(view.bounds, to: window).contains(rect) { return nil }
            current = view.superview
        }
        return Geometry(field: frame, caret: rect, scale: window.screen.scale)
    }

    private func sample(_ theme: String, accent: [Int], field: UITextField, window: UIWindow) {
        var last: UIImage?
        var rows: [String] = []
        var stable = 0
        let start = CACurrentMediaTime()
        defer { attach(last, rows: rows, theme: theme) }
        // Span two blinks. A pixel elsewhere in Name can match even while the caret is off.
        for _ in 0..<24 {
            let before = geometry(field, window: window)
            let image = capture(window)
            last = image
            let elapsed = CACurrentMediaTime() - start
            if let before, before == geometry(field, window: window), image.scale == before.scale,
               image.size == window.bounds.size, let full = ScreenshotPixels(image, region: before.field),
               let local = ScreenshotPixels(image, region: before.caret) {
                stable += 1
                let ink = full.ink(near: accent, tolerance: 30) != nil
                let caret = local.ink(near: accent, tolerance: 30) != nil
                rows.append("t=\(elapsed) stable=true full=\(ink) local=\(caret) both=\(ink && caret)")
                if ink && caret { return }
            } else {
                rows.append("t=\(elapsed) stable=false")
            }
            AppHarness.spin(timeout: 0.1)
        }
        guard stable == 24 else { return XCTFail("\(theme): only \(stable) stable, readable caret samples") }
        XCTFail("\(theme): no same-image accent ink in Name and its visible insertion point")
    }

    private func attach(_ last: UIImage?, rows: [String], theme: String) {
        if let last {
            let shot = XCTAttachment(image: last)
            shot.name = "\(theme)-caret"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let report = XCTAttachment(string: rows.joined(separator: "\n"))
        report.name = "\(theme)-caret-samples"
        report.lifetime = .keepAlways
        add(report)
    }

    // Match AppHarness.screenshot's composition, without its additional 0.3s before every shot.
    private func capture(_ window: UIWindow) -> UIImage {
        let overlays = (window.windowScene?.windows ?? []).filter {
            $0 !== window && !$0.isHidden && $0.windowLevel >= window.windowLevel
                && !String(describing: Swift.type(of: $0)).contains("Keyboard")
        }.sorted { $0.windowLevel < $1.windowLevel }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            for overlay in overlays {
                overlay.drawHierarchy(in: overlay.convert(overlay.bounds, to: window), afterScreenUpdates: true)
            }
        }
    }
}
