import SwiftUI
import XCTest

@testable import VoiceMux

/// The lock screen banner: what VoiceOver reads for it, and how it dims in place when its counts go stale.
@MainActor
final class AgentStatusLockScreenViewTests: XCTestCase {
    func testVoiceOverReadsBothCounts() {
        XCTAssertEqual(
            AgentStatusViews.accessibilityLabel(AgentStatusCounts(working: 3, waiting: 1)),
            "3 agents working, 1 waiting"
        )
        XCTAssertEqual(
            AgentStatusViews.accessibilityLabel(AgentStatusCounts(working: 1, waiting: 0)),
            "1 agent working, 0 waiting"
        )
    }

    /// The minimal island shows the waiting count when anything waits, else the working one.
    func testTheMinimalIslandPrefersWaiting() {
        let waiting = AgentStatusViews.minimal(AgentStatusCounts(working: 2, waiting: 1))
        XCTAssertEqual(waiting.state, .needsAttention)
        XCTAssertEqual(waiting.count, 1)
        let working = AgentStatusViews.minimal(AgentStatusCounts(working: 2, waiting: 0))
        XCTAssertEqual(working.state, .working)
        XCTAssertEqual(working.count, 2)
    }

    /// Stale counts dim where they stand: the banner keeps its size, and only its look changes.
    func testDimmedBannerKeepsItsLayout() throws {
        let current = try render(isCurrent: true)
        let dimmed = try render(isCurrent: false)
        XCTAssertEqual(current.width, dimmed.width)
        XCTAssertEqual(current.height, dimmed.height)
        XCTAssertNotEqual(current.dataProvider?.data as Data?, dimmed.dataProvider?.data as Data?, "nothing dimmed")
    }

    /// The banner sits on a dark tint, so its words are white whatever the phone's appearance. iOS 18 otherwise
    /// draws them black in light mode, unreadable on the tint.
    func testTheBannersWordsAreWhiteInLightMode() throws {
        let image = try render(isCurrent: true, scheme: .light)
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<$0 + 4]) }
        XCTAssertGreaterThan(pixels.filter { $0.allSatisfy { $0 > 245 } }.count, 50, "no white words")
        XCTAssertEqual(pixels.filter { $0[3] == 255 && $0[0..<3].allSatisfy { $0 < 30 } }.count, 0, "black words")
    }

    /// No word in the banner breaks: up to xxxLarge it stays one line, no taller than the orb or a count, whichever is
    /// taller, and its padding; at the accessibility sizes the counts may stack, at most two lines. From xLarge up, and
    /// at the default size with two-digit counts, "working" and "waiting" broke mid-word over several lines (flex's
    /// island capture of 2026-12-14).
    func testNoWordInTheBannerBreaksAtAnyTextSize() throws {
        for size in DynamicTypeSize.allCases {
            for counts in [AgentStatusCounts(working: 3, waiting: 1), AgentStatusCounts(working: 11, waiting: 4)] {
                try assertWholeLines(counts: counts, size: size)
            }
        }
    }

    /// The expanded island's counts cut no word short: where the one row is wider than the island, they stack, and
    /// stacked they fit. A row held to one line would otherwise end "wor…" at the larger text sizes.
    func testTheExpandedIslandStacksWhereTheRowWouldBeCut() throws {
        let width: CGFloat = 330
        for size in DynamicTypeSize.allCases {
            for counts in [AgentStatusCounts(working: 3, waiting: 1), AgentStatusCounts(working: 11, waiting: 4)] {
                let state = AgentStatusAttributes.ContentState(counts: counts, isCurrent: true)
                let row = try ideal(AgentStatusCountsRow(state: state), size: size)
                let stacked = try ideal(AgentStatusCountsRow(state: state, stacked: true), size: size)
                let shown = try ideal(AgentStatusExpandedCounts(state: state).frame(width: width), size: size)
                XCTAssertLessThanOrEqual(stacked.width, width, "stacked counts are cut at \(size) with \(counts)")
                let expected = row.width <= width ? row.height : stacked.height
                XCTAssertEqual(shown.height, expected, accuracy: 1, "a word is cut at \(size) with \(counts)")
            }
        }
    }

    private func ideal(_ view: some View, size: DynamicTypeSize) throws -> CGSize {
        let image = try XCTUnwrap(ImageRenderer(content: view.environment(\.dynamicTypeSize, size)).cgImage)
        return CGSize(width: image.width, height: image.height)
    }

    private func assertWholeLines(counts: AgentStatusCounts, size: DynamicTypeSize) throws {
        let banner = try render(isCurrent: true, size: size, counts: counts)
        let count = try XCTUnwrap(ImageRenderer(
            content: Text(verbatim: "3")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .environment(\.dynamicTypeSize, size)
        ).cgImage)
        let bannerPoints = CGFloat(banner.height) / 2
        let line = size.isAccessibilitySize ? 2 * CGFloat(count.height) + 2 : max(28, CGFloat(count.height))
        XCTAssertLessThanOrEqual(bannerPoints, line + 2 * 12 + 2, "a word breaks at \(size) with \(counts)")
    }

    private func render(
        isCurrent: Bool,
        scheme: ColorScheme = .dark,
        size: DynamicTypeSize = .large,
        counts: AgentStatusCounts = AgentStatusCounts(working: 3, waiting: 1)
    ) throws -> CGImage {
        let state = AgentStatusAttributes.ContentState(
            counts: counts,
            isCurrent: isCurrent
        )
        let renderer = ImageRenderer(
            content: AgentStatusLockScreenView(state: state, orb: AgentOrb.colors(theme: .dracula))
                .frame(width: 360)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, size)
        )
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage, "nothing rendered")
    }
}
