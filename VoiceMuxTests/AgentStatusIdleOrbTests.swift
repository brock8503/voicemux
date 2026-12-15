import SwiftUI
import XCTest

@testable import VoiceMux

/// When every agent is idle, the island and the lock screen show only the orb, not "● 0 working ● 0 waiting"
/// (the user's answer of 2026-12-14). Once an agent works or waits, the counts come back.
@MainActor
final class AgentStatusIdleOrbTests: XCTestCase {
    private let idle = AgentStatusAttributes.ContentState(counts: .zero, isCurrent: true)
    private let busy = AgentStatusAttributes.ContentState(
        counts: AgentStatusCounts(working: 3, waiting: 1),
        isCurrent: true
    )
    private let orb = AgentOrb.colors(theme: .dracula)

    func testVoiceOverSaysEveryAgentIsIdle() {
        XCTAssertEqual(AgentStatusViews.accessibilityLabel(.zero), "All agents idle")
    }

    func testTheLockScreenShowsTheOrbWithoutCountsWhenAllAreIdle() throws {
        let idleBanner = try colours(AgentStatusLockScreenView(state: idle, orb: orb).frame(width: 360))
        let busyBanner = try colours(AgentStatusLockScreenView(state: busy, orb: orb).frame(width: 360))
        XCTAssertGreaterThan(busyBanner.dots, 0, "the busy banner's dots weren't found")
        XCTAssertEqual(idleBanner.dots, 0, "the idle banner still shows count dots")
        XCTAssertGreaterThan(idleBanner.orb, 0, "the idle banner has no orb")
    }

    func testTheCompactIslandShowsTheOrbWhenAllAreIdle() throws {
        let leading = try colours(AgentStatusCompactLeading(state: idle, orb: orb))
        XCTAssertEqual(leading.dots, 0, "the idle island's leading side still shows a count")
        XCTAssertGreaterThan(leading.orb, 0, "the idle island's leading side has no orb")
        let trailing = ImageRenderer(content: AgentStatusCompactTrailing(state: idle)).cgImage
        XCTAssertEqual(try trailing.map { try colours(image: $0).dots } ?? 0, 0, "the idle trailing side has a count")

        XCTAssertGreaterThan(try colours(AgentStatusCompactLeading(state: busy, orb: orb)).dots, 0)
        XCTAssertGreaterThan(try colours(AgentStatusCompactTrailing(state: busy)).dots, 0)
    }

    func testTheMinimalIslandShowsTheOrbWhenAllAreIdle() throws {
        let minimal = try colours(AgentStatusMinimal(state: idle, orb: orb))
        XCTAssertEqual(minimal.dots, 0, "the idle minimal island still shows a count")
        XCTAssertGreaterThan(minimal.orb, 0, "the idle minimal island has no orb")
        XCTAssertGreaterThan(try colours(AgentStatusMinimal(state: busy, orb: orb)).dots, 0)
    }

    /// Pixels of the count dots' green or orange, and of the orb's accent (Dracula's purple), drawn on dark at 2x.
    private func colours(_ view: some View) throws -> (dots: Int, orb: Int) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        return try colours(image: XCTUnwrap(renderer.cgImage, "nothing rendered"))
    }

    private func colours(image: CGImage) throws -> (dots: Int, orb: Int) {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var dots = 0, orbPixels = 0
        for index in stride(from: 0, to: bytes.count, by: 4) where bytes[index + 3] == 255 {
            let red = Int(bytes[index]), green = Int(bytes[index + 1]), blue = Int(bytes[index + 2])
            let isGreen = green > 150 && red < 120 && blue < 140
            let isOrange = red > 220 && (110...190).contains(green) && blue < 70
            if isGreen || isOrange { dots += 1 }
            if blue > 200 && red > 140 && green < red && green < blue { orbPixels += 1 }
        }
        return (dots, orbPixels)
    }
}
