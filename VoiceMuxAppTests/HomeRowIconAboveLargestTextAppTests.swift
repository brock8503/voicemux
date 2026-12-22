import UIKit
import XCTest
@testable import VoiceMux

/// Home's rows put their glyph above the names at the accessibility text sizes, so a long name has the row's width
/// rather than a column of a few letters beside the glyph, where "Production" broke as "Producti" / "on". Below
/// them the glyph stays beside the names. (HomeRowIconAboveLargestTextUITests, moved in process.)
@MainActor
final class HomeRowIconAboveLargestTextAppTests: XCTestCase {
    private let serverName = "Production build server in the basement rack"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    private func launchHome(largest: Bool) {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_DEBUG_SERVER_NAME"] = serverName
        AppHarness.launch(environment, contentSize: largest ? .accessibilityExtraExtraExtraLarge : nil)
    }

    /// LibraryHomeRowIcon is hidden from VoiceOver. The helper for labelled descendants excludes hidden or
    /// unlabelled nodes, so find the row's exact symbol in the automation tree and require the entire image inside.
    private func glyphAndRow(_ identifier: String) -> (glyph: CGRect, row: CGRect)? {
        guard let found = AXDriver.waitForSettled(identifier, timeout: 20) else { return nil }
        if !AXDriver.isHittable(found) { AXDriver.scrollToVisible(found) }
        guard let row = AXDriver.waitForSettled(identifier, timeout: 2) else { return nil }
        let rowFrame = row.accessibilityFrame
        let symbol = identifier == "library.server.row" ? "server.rack" : "rectangle.split.3x1"
        let matches = AXDriver.findAll { $0 == symbol }.filter {
            !$0.accessibilityFrame.isEmpty && rowFrame.contains($0.accessibilityFrame)
        }
        XCTAssertEqual(matches.count, 1, "expected one \(symbol) within \(identifier) at \(rowFrame)")
        guard let glyph = matches.first else { return nil }
        XCTAssertTrue(glyph.accessibilityTraits.contains(.image) || glyph is UIImageView, "\(symbol) isn't an image")
        return (glyph.accessibilityFrame, rowFrame)
    }

    func testTheGlyphGoesAboveTheNamesAtTheLargestTextSize() throws {
        launchHome(largest: true)
        XCTAssertNotNil(AXDriver.waitForSettled("library.server.row", timeout: 20), "no server row")
        AppHarness.attachScreenshot("home-rows-largest-text", to: self)
        for identifier in ["library.server.row", "library.session.resume"] {
            let parts = try XCTUnwrap(glyphAndRow(identifier), "no \(identifier) glyph")
            XCTAssertLessThan(parts.glyph.maxY, parts.row.midY, "\(identifier)'s glyph is beside its names: \(parts)")
        }
    }

    func testTheGlyphStaysBesideTheNamesAtTheDefaultTextSize() throws {
        launchHome(largest: false)
        XCTAssertNotNil(AXDriver.waitForSettled("library.server.row", timeout: 20), "no server row")
        AppHarness.attachScreenshot("home-rows-default-text", to: self)
        for identifier in ["library.server.row", "library.session.resume"] {
            let parts = try XCTUnwrap(glyphAndRow(identifier), "no \(identifier) glyph")
            XCTAssertEqual(
                parts.glyph.midY, parts.row.midY, accuracy: parts.row.height * 0.15,
                "\(identifier)'s glyph isn't beside its names: \(parts)"
            )
        }
    }
}
