import IOSurface
import UIKit
import XCTest

@testable import VoiceMux

/// A resize as a pane first connects, over the renderer's first frame: its background, before the pane's rows were
/// drawn. A hold copies the frame on screen and shows the copy until the redraw settles, so a copy of that frame
/// covered the pane's rows, drawn a moment later, with the background for the whole hold (762 ms on the iMac's
/// simulator, 1 connect in 5; once on the phone). The frame's rows say nothing is drawn (`GhosttyFrameRows`), and a
/// hold over it shows nothing worth keeping.
extension TmuxTerminalSessionShutdownDrainTests {
    func testAResizeOverAFrameWithNothingDrawnHoldsNoFrame() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let layer = try XCTUnwrap(GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer))
        try await waitForFrame(layer)
        let drawn = try XCTUnwrap(layer.value(forKey: GhosttyFrameRows.layerKey) as? Data)
        XCTAssertNotNil(try GhosttyFrameRows(drawn).contentBottom, "the pane's frame has no rows drawn")

        // The first frame's rows, as the fork publishes them for a frame with nothing on it: -1 for none.
        layer.setValue(Self.nothingDrawnRows, forKey: GhosttyFrameRows.layerKey)
        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertFalse(surface.isHoldingRedraw, "a resize held the frame with nothing drawn over the pane's rows")

        // The same resize over the pane's drawn rows still holds them while its redraw settles.
        layer.setValue(drawn, forKey: GhosttyFrameRows.layerKey)
        fixture.session.noteClientSizeSent(.init(cols: 83, rows: 44))
        XCTAssertEqual(surface.redrawHoldCause, .resize, "a resize over the pane's drawn rows held nothing")

        await fixture.session.shutdown()
    }

    /// Rows that say something is drawn over a surface that holds nothing: a swap chain's surface reused and then
    /// discarded at the wrong size reads as zeros, alpha and all (`GhosttyIOSurfaceFrame.hasPixels`).
    func testAResizeOverAFrameWithNoPixelsHoldsNoFrame() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let layer = try XCTUnwrap(GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer))
        try await waitForFrame(layer)
        let (width, height) = try XCTUnwrap(GhosttyIOSurfaceFrame.dimensions(in: layer))
        let empty = try XCTUnwrap(IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241
        ]))
        layer.contents = empty
        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertFalse(surface.isHoldingRedraw, "a resize held a frame with no pixels over the pane's rows")

        await fixture.session.shutdown()
    }

    /// A pane hidden before it drew keeps no frame as it hides: a switch back, or a resize while hidden, would hold
    /// that background over its rows as the resize above would.
    func testAPaneHiddenBeforeItDrewKeepsNoFrame() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let layer = try XCTUnwrap(GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer))
        try await waitForFrame(layer)
        let drawn = try XCTUnwrap(layer.value(forKey: GhosttyFrameRows.layerKey) as? Data)

        // -1 is the fork's none; 0, a bottom at the top edge, is no row drawn either. A cleared shell's prompt row
        // ends a row's height down, so it is drawn.
        for content: Float in [-1, 0] {
            layer.setValue(Self.rows(content: content), forKey: GhosttyFrameRows.layerKey)
            surface.keepFrameAsItHides()
            XCTAssertNil(surface.frameAsHidden, "the pane kept its frame with nothing drawn (\(content)) as it hid")
            // A switch back holds the pane left until this pane's first rows, as it did once a kept frame expired.
            XCTAssertNil(surface.ownFrameForSwitch(), "a switch back would hold the blank frame (\(content))")
        }

        layer.setValue(drawn, forKey: GhosttyFrameRows.layerKey)
        surface.keepFrameAsItHides()
        XCTAssertNotNil(surface.frameAsHidden, "the pane kept no frame of its drawn rows as it hid")

        await fixture.session.shutdown()
    }

    /// `cursor_top`, `cursor_bottom` and `content_bottom` at -1, version 1 (`GhosttyFrameRows.init(_:)`).
    private static var nothingDrawnRows: Data { rows(content: -1) }

    /// No cursor, `content_bottom` at `content`, version 1.
    private static func rows(content: Float) -> Data {
        var data = Data()
        for value: Float in [-1, -1, content] {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        withUnsafeBytes(of: UInt32(1).littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// Waits for a frame with the pane's rows drawn: the renderer's first can be the background alone.
    private func waitForFrame(_ layer: CALayer) async throws {
        for _ in 0..<150 {
            if layer.contents != nil, let data = layer.value(forKey: GhosttyFrameRows.layerKey) as? Data,
               (try? GhosttyFrameRows(data).contentBottom) != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("the pane showed no frame with its rows drawn")
    }
}
