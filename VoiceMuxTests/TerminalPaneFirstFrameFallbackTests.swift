import XCTest
@testable import VoiceMux

/// A pane slow to show its first frame shows the frame its renderer has, if that frame is at the surface's width,
/// whatever its height: a layout a row off (pane-border-status, build 504384) must not leave the pane blank and the
/// keyboard dead. A frame at another width was drawn for another size, and the pane keeps waiting for its own.
final class TerminalPaneFirstFrameFallbackTests: XCTestCase {
    /// The phone's pane: 76 x 118 cells of 25 x 48 px, its layer a row taller.
    private let surface = GhosttySurfaceDisplayMetrics(contentScale: 2.5, pixelWidth: 1900, pixelHeight: 5664)

    func testAFrameARowTallerOrShorterAtTheSurfacesWidthIsShown() {
        for (width, height) in [(1900, 5712), (1900, 5616), (1899, 5712), (1901, 4000)] {
            XCTAssertTrue(
                TerminalPaneRenderer.firstFrameFallback(width: width, height: height, expected: surface),
                "\(width)x\(height)"
            )
        }
    }

    func testAFrameAtAnotherWidthOrWithNoHeightIsNot() {
        for (width, height) in [(1875, 5664), (1925, 5712), (1902, 5664), (1900, 0)] {
            XCTAssertFalse(
                TerminalPaneRenderer.firstFrameFallback(width: width, height: height, expected: surface),
                "\(width)x\(height)"
            )
        }
    }
}
