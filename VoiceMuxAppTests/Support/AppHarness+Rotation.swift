import UIKit
import XCTest

/// Turning the app in process. The scene's own geometry request turns it as the device would, in about 0.05 s on
/// the M4 sims, and stills taken after it are the right way up (XCUITest's landscape stills are rotated and half
/// black). `AppHarness.tearDown` turns it back upright.
@MainActor
extension AppHarness {
    /// Turns the app to `orientation` (`.portrait`, `.landscapeLeft` or `.landscapeRight`) once any presentation
    /// under way has ended, and waits until the window's bounds have swapped, its size class says so, and nothing
    /// is still moving. Fails, and says false, when the turn doesn't land.
    @discardableResult
    static func rotate(
        to orientation: UIInterfaceOrientation, timeout: TimeInterval = 5,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        guard let window = root, let scene = window.windowScene else {
            XCTFail("no window to turn", file: file, line: line)
            return false
        }
        let mask: UIInterfaceOrientationMask = switch orientation {
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .portraitUpsideDown: .portraitUpsideDown
        default: .portrait
        }
        // A turn asked for while a cover comes in can be lost, as the device's turn can (backlog 8e24175).
        waitForTransitions()
        let refusal = Refusal()
        // The error handler's queue isn't documented: hop to the main actor rather than assume it.
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            let text = "\(error)"
            Task { @MainActor in refusal.text = text }
        }
        guard turnLands(scene, in: window, to: orientation, timeout: timeout) else {
            XCTFail("the app didn't turn to \(orientation.rawValue): bounds \(window.bounds), scene "
                    + "\(scene.interfaceOrientation.rawValue), refusal \(refusal.text ?? "none")",
                    file: file, line: line)
            return false
        }
        return true
    }

    /// Turns the app back upright whenever it isn't, as `rotate(to:)` waits, without failing the test that tears
    /// down; a restore that doesn't land is logged, as the next test would start on its side.
    static func restoreOrientation() {
        guard let window = root, let scene = window.windowScene, scene.interfaceOrientation != .portrait else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        if !turnLands(scene, in: window, to: .portrait, timeout: 5) {
            print("AppHarness: tearDown couldn't turn the app upright: bounds \(window.bounds), scene "
                  + "\(scene.interfaceOrientation.rawValue)")
        }
    }

    /// Waits until the scene is at `orientation`, the window's bounds have swapped and its size class says so,
    /// then for anything still moving.
    private static func turnLands(
        _ scene: UIWindowScene, in window: UIWindow, to orientation: UIInterfaceOrientation, timeout: TimeInterval
    ) -> Bool {
        let wantsLandscape = orientation.isLandscape
        let landed = spin(timeout: timeout) {
            let bounds = window.bounds
            let compactHeight = window.traitCollection.verticalSizeClass == .compact
            return scene.interfaceOrientation == orientation
                && (wantsLandscape ? bounds.width > bounds.height : bounds.height > bounds.width)
                && compactHeight == wantsLandscape
        }
        guard landed else { return false }
        waitForTransitions()
        spin(timeout: 0.3)
        return true
    }
}

/// A geometry request's refusal, set from its error handler on the main actor.
@MainActor
private final class Refusal {
    var text: String?
}
