import CoreGraphics
import XCTest

@testable import VoiceMux

/// What a pane switch shows over the arriving pane, and how long (pane-switch matrix, 2026-12-16): the arriving
/// pane's own last screen at once; the pane left's frame only over a pane that never drew, and only until its first
/// rows; nothing for a window's switch, whose pane tmux doesn't resize.
final class GhosttyPaneSwitchHoldTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    // MARK: The frame a switch holds

    /// A window's switch shows a pane already at its size: no hold, and neither frame is read, as the pane left is
    /// hidden by tmux's window change and reads as zeros.
    func testAWindowsSwitchHoldsNothingAndReadsNoFrame() {
        var reads = 0
        let hold = GhosttyPaneSwitchHold.choose(
            resizes: false, widens: false,
            kept: { reads += 1; return Self.image() }(), own: { reads += 1; return Self.image() }()
        )
        guard case .none = hold else { return XCTFail("a window's switch held \(hold)") }
        XCTAssertEqual(reads, 0)
    }

    /// A full-screen program's screen kept at the size the pane shows at comes first.
    func testAKeptScreenAtItsSizeComesFirst() {
        let kept = Self.image()
        let hold = GhosttyPaneSwitchHold.choose(resizes: true, widens: false, kept: kept, own: Self.image())
        guard case .kept(let held) = hold else { return XCTFail("held \(hold)") }
        XCTAssertTrue(held === kept)
    }

    /// A pane that drew before shows its own last screen, not the pane left's.
    func testAPaneThatDrewShowsItsOwnScreen() {
        let own = Self.image()
        let hold = GhosttyPaneSwitchHold.choose(resizes: true, widens: false, kept: nil, own: own)
        guard case .own(let held) = hold else { return XCTFail("held \(hold)") }
        XCTAssertTrue(held === own)
    }

    /// Only a pane that never drew (or whose screen reads as zeros) holds the pane left's frame.
    func testAPaneThatNeverDrewHoldsThePaneLeftUntilItsFirstRows() {
        let hold = GhosttyPaneSwitchHold.choose(resizes: true, widens: false, kept: nil, own: nil)
        guard case .leavingUntilFirstRows = hold else { return XCTFail("held \(hold)") }
    }

    /// A switch that widens the pane (a zoomed window's hidden pane, kept at its split width until tmux answers) holds
    /// the pane left's frame until the resize and the reprint: the pane's own screen, and its first rows, are at the
    /// split width, so neither shows, and the own screen isn't read.
    func testAWideningSwitchHoldsThePaneLeftAndReadsNoOwnScreen() {
        var ownReads = 0
        let hold = GhosttyPaneSwitchHold.choose(
            resizes: true, widens: true, kept: nil, own: { ownReads += 1; return Self.image() }()
        )
        guard case .leaving = hold else { return XCTFail("a widening switch held \(hold)") }
        XCTAssertEqual(ownReads, 0)
    }

    /// A full-screen program's screen kept at the widened size still comes first.
    func testAWideningSwitchStillShowsAKeptScreen() {
        let kept = Self.image()
        let hold = GhosttyPaneSwitchHold.choose(resizes: true, widens: true, kept: kept, own: Self.image())
        guard case .kept(let held) = hold else { return XCTFail("held \(hold)") }
        XCTAssertTrue(held === kept)
    }

    // MARK: The first rows end the hold

    /// A pane that never drew showed the empty background for 100 to 400 ms when shown at once (fix 1), and the pane
    /// left for a quiet window or more when held (main). Its first rows end the hold at once.
    func testFirstRowsEndASwitchsHoldThatAwaitsThem() throws {
        var settle = GhosttyRedrawSettle()
        XCTAssertTrue(settle.begin(.paneSwitch, at: at(0), awaitsReprint: true))
        settle.awaitFirstRows()
        XCTAssertTrue(settle.awaitsFirstRows)
        let summary = try XCTUnwrap(settle.endForFirstRows(at: at(40)))
        XCTAssertEqual(summary.ending, .firstRows)
        XCTAssertEqual(summary.duration, .milliseconds(40))
        XCTAssertFalse(settle.isHolding)
        XCTAssertFalse(settle.awaitsFirstRows, "the next hold would end at the first frame")
        XCTAssertEqual(GhosttyRedrawSettle.Ending.firstRows.rawValue, "first_rows")
    }

    /// A hold over a pane that drew before (its own screen held, or a kept one) waits for its redraw as before: a
    /// frame from the pane isn't the redraw at tmux's new size.
    func testFirstRowsLeaveAHoldThatDoesntAwaitThem() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        XCTAssertNil(settle.endForFirstRows(at: at(40)))
        XCTAssertTrue(settle.isHolding)
    }

    /// Only a switch's hold awaits first rows; with no hold there is nothing to await.
    func testOnlyASwitchsHoldAwaitsFirstRows() {
        var idle = GhosttyRedrawSettle()
        idle.awaitFirstRows()
        XCTAssertFalse(idle.awaitsFirstRows)
        XCTAssertNil(idle.endForFirstRows(at: at(0)))

        var resize = GhosttyRedrawSettle()
        resize.begin(.resize, at: at(0))
        resize.awaitFirstRows()
        XCTAssertFalse(resize.awaitsFirstRows)
    }

    /// A hold that ended otherwise (input, its cap) leaves no wait for the next one.
    func testAHoldEndedOtherwiseLeavesNoFirstRowsWait() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        settle.awaitFirstRows()
        XCTAssertEqual(settle.noteInput(at: at(10))?.ending, .input)
        XCTAssertFalse(settle.awaitsFirstRows)
    }

    // MARK: Pixels, not rows, say the renderer drew

    /// A hidden pane's released swap chain reads as zeros, alpha and all, while its rows metadata still says rows
    /// were drawn: held, it showed black (fix 1b). Any frame Ghostty drew is opaque.
    func testAFrameOfZerosHasNoPixels() {
        XCTAssertFalse(Self.frame(width: 8, height: 6).hasPixels)
    }

    func testAnOpaqueFrameHasPixels() {
        XCTAssertTrue(Self.frame(width: 8, height: 6, opaque: [(0, 0), (7, 5), (4, 3), (0, 5), (7, 0)]).hasPixels)
    }

    func testOneOpaqueSampleIsEnough() {
        XCTAssertTrue(Self.frame(width: 8, height: 6, opaque: [(4, 3)]).hasPixels, "the centre")
        XCTAssertTrue(Self.frame(width: 8, height: 6, opaque: [(7, 5)]).hasPixels, "the bottom right corner")
    }

    func testAnEmptyFrameHasNoPixels() {
        XCTAssertFalse(Self.frame(width: 0, height: 0).hasPixels)
        XCTAssertFalse(Self.frame(width: 1, height: 0).hasPixels)
    }

    /// Rows padded past their pixels (an IOSurface's row stride) are sampled at the right offsets.
    func testAPaddedRowIsSampledAtItsStride() {
        XCTAssertTrue(Self.frame(width: 3, height: 3, bytesPerRow: 16, opaque: [(2, 2)]).hasPixels)
        XCTAssertFalse(Self.frame(width: 3, height: 3, bytesPerRow: 16, opaque: [(3, 2)]).hasPixels, "padding")
    }

    private static func frame(
        width: Int, height: Int, bytesPerRow: Int? = nil, opaque: [(Int, Int)] = []
    ) -> GhosttyIOSurfaceFrame {
        let stride = bytesPerRow ?? width * 4
        var bytes = Data(count: stride * height)
        for (column, row) in opaque { bytes[row * stride + column * 4 + 3] = 0xFF }
        return GhosttyIOSurfaceFrame(width: width, height: height, bytesPerRow: stride, bytes: bytes)
    }

    private static func image() -> CGImage {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return context!.makeImage()!
    }
}
