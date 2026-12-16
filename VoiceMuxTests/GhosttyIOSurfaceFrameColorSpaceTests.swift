import CoreGraphics
import IOSurface
import QuartzCore
import XCTest
@testable import VoiceMux

/// A held frame's picture keeps the colour space Ghostty drew it in: its surfaces are Display P3, and a picture read
/// as sRGB showed a held frame's colours shifted (scroll matrix, 2026-12-15).
final class GhosttyIOSurfaceFrameColorSpaceTests: XCTestCase {
    func testAPictureKeepsTheColourSpaceItsSurfaceIsTaggedWith() throws {
        let surface = try makeSurface()
        let displayP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, try XCTUnwrap(displayP3.copyPropertyList()))
        let image = try GhosttyIOSurfaceFrame.read(from: layer(showing: surface)).image()
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
    }

    func testAPictureOfAnUntaggedSurfaceIsSRGB() throws {
        let image = try GhosttyIOSurfaceFrame.read(from: layer(showing: makeSurface())).image()
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
    }

    func testAPartOfATaggedSurfaceKeepsItsColourSpace() throws {
        let surface = try makeSurface()
        let displayP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, try XCTUnwrap(displayP3.copyPropertyList()))
        let part = CGRect(x: 1, y: 1, width: 2, height: 2)
        let image = try GhosttyIOSurfaceFrame.read(from: layer(showing: surface), sourceRect: part).image()
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
    }

    private func makeSurface() throws -> IOSurface {
        try XCTUnwrap(IOSurface(properties: [
            .width: 4, .height: 4, .bytesPerElement: 4, .bytesPerRow: 16, .pixelFormat: UInt32(0x4247_5241)
        ]))
    }

    private func layer(showing surface: IOSurface) -> CALayer {
        let layer = CALayer()
        layer.contents = surface
        return layer
    }
}
