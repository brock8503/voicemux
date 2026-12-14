import CoreGraphics
import XCTest

@testable import VoiceMux

/// A held frame's picture that moves under its hold shows the pane's rows shifted: each move is logged as
/// `redraw.heldMoved`, so a phone log tells a moved picture from a frame the hold never covered.
final class GhosttyHeldPictureMovesTests: XCTestCase {
    private func picture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    func testAPictureMovingUnderItsHoldReportsHowFar() throws {
        let frame = try picture()
        var moves = GhosttyHeldPictureMoves()
        XCTAssertNil(moves.note(frame: frame, top: -459.3), "the first place isn't a move")
        XCTAssertNil(moves.note(frame: frame, top: -459.1), "under half a point isn't a move")
        XCTAssertEqual(try XCTUnwrap(moves.note(frame: frame, top: -264.6)), 194.5, accuracy: 0.01)
    }

    func testANewFrameOrNoneStartsAgain() throws {
        var moves = GhosttyHeldPictureMoves()
        XCTAssertNil(moves.note(frame: try picture(), top: 0))
        XCTAssertNil(moves.note(frame: try picture(), top: 100), "another hold's frame starts from its own place")
        XCTAssertNil(moves.note(frame: nil, top: 0))
        XCTAssertNil(moves.note(frame: try picture(), top: 50))
    }

    func testAHoldLogsAFewMovesAtMost() throws {
        let frame = try picture()
        var moves = GhosttyHeldPictureMoves()
        _ = moves.note(frame: frame, top: 0)
        let logged = (1...20).compactMap { moves.note(frame: frame, top: CGFloat($0) * 10) }
        XCTAssertEqual(logged.count, GhosttyHeldPictureMoves.perHoldLimit)
    }

    func testAMoveIsLoggedWithItsCauseRowsAndRise() throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let frame = try picture()
        var moves = GhosttyHeldPictureMoves()
        for top in [-459.3, -459.3, -264.6] as [CGFloat] {
            moves.noteAndLog(frame: frame, top: top, .init(
                cause: .anchorSearch, rise: 264.6, lift: 0, cellHeight: 17.7, surface: "s1"
            ))
        }
        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").filter { $0.contains("redraw.heldMoved") }
        XCTAssertEqual(lines.count, 1, "\(lines)")
        let line = String(try XCTUnwrap(lines.first))
        for field in ["cause=anchor_search", "dy=194.7", "rows=11.0", "rise=264.6", "lift=0.0", "surface=s1"] {
            XCTAssertTrue(line.contains(field), "\(field) missing: \(line)")
        }
    }

    /// A clear too late to hold shows the reprint; the phone's log has it without detailed logging.
    func testOnlyALateClearIsLoggedAtInfo() {
        let outcomes: [TerminalPaneRenderer.ClearOutcome] = [
            .held, .holding, .extended, .offScreen, .scrolledUp, .tooLate, .late
        ]
        XCTAssertEqual(outcomes.filter(\.isLoggedAtInfo), [.late])
    }
}
