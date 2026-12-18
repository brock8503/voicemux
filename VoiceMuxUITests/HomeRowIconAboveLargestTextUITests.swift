import XCTest

/// Home's rows put their glyph above the names at the accessibility text sizes, so a long name has the row's width
/// rather than a column of a few letters beside the glyph, where "Production" broke as "Producti" / "on". Below
/// them the glyph stays beside the names.
final class HomeRowIconAboveLargestTextUITests: VoiceMuxUITestCase {
    private let serverName = "Production build server in the basement rack"

    private func launchHome(largest: Bool) {
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = serverName
        launchSimulatorApp()
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The row's glyph (hidden from VoiceOver, but listed in the XCUI tree) and the row. Beside the names the glyph
    /// sits at the row's middle; above them, in its top half. (A name's frame starts at the glyph either way.)
    private func glyphAndRow(_ identifier: String) -> (glyph: CGRect, row: CGRect)? {
        let row = app.descendants(matching: .any)[identifier].firstMatch
        guard row.waitForExistence(timeout: 20) else { return nil }
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        let glyph = row.images.firstMatch
        guard glyph.exists else { return nil }
        return (glyph.frame, row.frame)
    }

    func testTheGlyphGoesAboveTheNamesAtTheLargestTextSize() throws {
        launchHome(largest: true)
        attachScreenshot("home-rows-largest-text")
        for identifier in ["library.server.row", "library.session.resume"] {
            let parts = try XCTUnwrap(glyphAndRow(identifier), "no \(identifier) glyph")
            XCTAssertLessThan(parts.glyph.maxY, parts.row.midY, "\(identifier)'s glyph is beside its names: \(parts)")
        }
    }

    func testTheGlyphStaysBesideTheNamesAtTheDefaultTextSize() throws {
        launchHome(largest: false)
        attachScreenshot("home-rows-default-text")
        for identifier in ["library.server.row", "library.session.resume"] {
            let parts = try XCTUnwrap(glyphAndRow(identifier), "no \(identifier) glyph")
            XCTAssertEqual(
                parts.glyph.midY, parts.row.midY, accuracy: parts.row.height * 0.15,
                "\(identifier)'s glyph isn't beside its names: \(parts)"
            )
        }
    }
}
