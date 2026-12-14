import SwiftUI
import XCTest

@testable import VoiceMux

/// The lock screen's orb is the app's still orb: the same bars at rest, and the theme's colours as the activity
/// carries them, so the two can't drift apart.
@MainActor
final class AgentStatusViewsSnapshotTests: XCTestCase {
    /// The static orb's bars are the animated orb's when it holds still with no audio, at any time.
    func testTheStaticBarsAreTheOrbsHeldStill() {
        for time in [0, 0.7, 12.3] {
            let held = AgentOrb.barHeights(level: 0, history: [], time: time, breathes: false)
            XCTAssertEqual(held.count, AgentOrbStatic.restingHeights.count)
            for (still, expected) in zip(AgentOrbStatic.restingHeights, held) {
                XCTAssertEqual(still, expected, accuracy: 0.0001)
            }
        }
    }

    /// Only a still orb with no audio is drawn static. Reduce Motion and UI tests keep the timeline, holding it still.
    func testOnlyAStillSilentOrbIsDrawnStatic() {
        XCTAssertTrue(AgentOrb(level: 0, activity: .listening, diameter: 32, isStill: true).drawsStatic)
        XCTAssertFalse(AgentOrb(level: 0.4, activity: .listening, diameter: 32, isStill: true).drawsStatic)
        XCTAssertFalse(AgentOrb(level: 0, activity: .listening, diameter: 32).drawsStatic)
    }

    /// The activity carries the theme's own colours: the accent, its light tint, and the terminal's background.
    func testTheActivityCarriesTheThemesColours() {
        for theme in [TerminalTheme.dracula, .voicemuxLight] {
            let colors = AgentOrb.colors(theme: theme)
            XCTAssertEqual(colors.bottom, theme.paletteHex(AgentAccent.paletteIndex), "\(theme)")
            XCTAssertEqual(colors.ink, theme.terminalBackgroundHex, "\(theme)")
            XCTAssertNotEqual(colors.top, colors.bottom, "\(theme): the top is the accent's tint")
        }
    }

    /// Drawn from the activity's hex colours, the lock screen's orb matches the app's still orb pixel for pixel,
    /// within a step of rounding. Both renders skip the timeline and set the theme.
    func testTheLockScreenOrbDrawsLikeTheAppsStillOrb() throws {
        for theme in [TerminalTheme.dracula, .voicemuxLight] {
            let app = try pixels(
                AgentOrb(level: 0, activity: .listening, diameter: 40, isStill: true)
                    .environment(\.voicemuxAppTheme, theme)
            )
            let lockScreen = try pixels(
                AgentOrbStatic(colors: AgentOrb.colors(theme: theme), diameter: 40)
                    .environment(\.voicemuxAppTheme, theme)
            )
            XCTAssertEqual(app.count, lockScreen.count, "\(theme)")
            let largest = zip(app, lockScreen).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(largest, 2, "\(theme): the orbs differ by \(largest) in a channel")
            XCTAssertGreaterThan(Set(app).count, 4, "\(theme): nothing was drawn")
        }
    }

    /// The view's RGBA bytes, drawn on a clear 48-point square at 2x.
    private func pixels(_ view: some View) throws -> [UInt8] {
        let renderer = ImageRenderer(content: view.frame(width: 48, height: 48))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "nothing rendered")
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }
}
