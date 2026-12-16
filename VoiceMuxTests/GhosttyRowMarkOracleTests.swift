@testable import VoiceMux
import XCTest

final class GhosttyRowMarkOracleTests: XCTestCase {
    private typealias Pixel = GhosttyRowMarks.Pixel
    private static let background = Pixel(30, 30, 46)
    private static let text = Pixel(205, 214, 244)

    /// A pixel row as the pane draws `row`'s mark from `repaint`: padding, three cells `cell` wide with a soft
    /// pixel between them, then text.
    private static func pixels(row: Int, repaint: Int, cell: Int = 7, padding: Int = 4) -> [Pixel] {
        var pixels = Array(repeating: background, count: padding)
        for digit in GhosttyRowMarks.digits(of: GhosttyRowMarks.code(row: row, repaint: repaint)) {
            let colour = GhosttyRowMarks.colours[digit]
            let pixel = Pixel(colour.red ? 255 : 0, colour.green ? 255 : 0, colour.blue ? 255 : 0)
            pixels += [Pixel(128, 128, 128)] + Array(repeating: pixel, count: cell - 1)
        }
        return pixels + Array(repeating: text, count: 20)
    }

    /// A frame's readings: `rows` rows from `first`, each `height` pixel rows tall.
    private static func readings(first: Int, rows: Int, repaint: Int = 0, height: Int = 14)
        -> [GhosttyRowMarkOracle.Reading] {
        (first..<first + rows).flatMap { row in
            Array(repeating: GhosttyRowMarkOracle.reading(of: pixels(row: row, repaint: repaint)), count: height)
        }
    }

    func testEveryCodeSpellsItselfWithNoDigitBesideItsTwin() {
        for code in 0..<GhosttyRowMarks.codes {
            let digits = GhosttyRowMarks.digits(of: code)
            XCTAssertNotEqual(digits[0], digits[1], "code \(code)")
            XCTAssertNotEqual(digits[1], digits[2], "code \(code)")
            XCTAssertEqual(GhosttyRowMarks.code(digits: digits), code)
        }
        XCTAssertNil(GhosttyRowMarks.code(digits: [1, 1, 2]))
    }

    func testAPixelRowReadsItsMarkPastThePaddingAndSoftEdges() {
        let reading = GhosttyRowMarkOracle.reading(of: Self.pixels(row: 41, repaint: 2))
        XCTAssertEqual(reading, .code(GhosttyRowMarks.code(row: 41, repaint: 2)))
    }

    func testBackgroundAndTextReadAsNoMark() {
        XCTAssertEqual(GhosttyRowMarkOracle.reading(of: Array(repeating: Self.background, count: 40)), .none)
        XCTAssertEqual(GhosttyRowMarkOracle.reading(of: Array(repeating: Self.text, count: 40)), .none)
    }

    func testTwoMarksBlendedReadAsABlend() {
        let half = Pixel(128, 128, 0)
        XCTAssertEqual(GhosttyRowMarkOracle.reading(of: [Self.background] + Array(repeating: half, count: 8)), .blend)
    }

    func testAShortBlendAtTheStripsEdgeIsTheEdgeButOneInsideIsTwoPictures() {
        let blend = GhosttyRowMarkOracle.Reading.blend
        var oracle = GhosttyRowMarkOracle()
        oracle.observe(Self.readings(first: 10, rows: 5) + [blend, blend], time: 1, moving: true)
        oracle.observe([blend, blend] + Self.readings(first: 10, rows: 5), time: 2, moving: true)
        // The padding below the last row reads as no mark: the blend above it is still the picture's edge.
        oracle.observe(Self.readings(first: 10, rows: 5) + [blend, blend, .none, .none], time: 2, moving: true)
        XCTAssertTrue(oracle.violations.isEmpty, oracle.report)
        oracle.observe(Self.readings(first: 10, rows: 2) + [blend, blend] + Self.readings(first: 12, rows: 2), time: 3,
                       moving: true)
        oracle.observe(Self.readings(first: 10, rows: 5) + Array(repeating: blend, count: 4), time: 4, moving: false)
        XCTAssertEqual(oracle.violations.map(\.kind), [.blend, .blend], oracle.report)
    }

    func testRowsInOrderFromOneRepaintPass() {
        var oracle = GhosttyRowMarkOracle()
        oracle.observe(Self.readings(first: 10, rows: 30), time: 1, moving: true)
        XCTAssertTrue(oracle.violations.isEmpty, oracle.report)
        XCTAssertEqual(oracle.frames, 1)
    }

    func testARowDrawnTwiceIsOutOfOrder() {
        var oracle = GhosttyRowMarkOracle()
        let frame = Self.readings(first: 10, rows: 5) + Self.readings(first: 14, rows: 5)
        oracle.observe(frame, time: 1, moving: false)
        XCTAssertEqual(oracle.violations.map(\.kind), [.order], oracle.report)
    }

    func testRowsFromTwoRepaintsAreMixed() {
        var oracle = GhosttyRowMarkOracle()
        let frame = Self.readings(first: 10, rows: 5, repaint: 0) + Self.readings(first: 15, rows: 5, repaint: 1)
        oracle.observe(frame, time: 1, moving: true)
        XCTAssertEqual(oracle.violations.map(\.kind), [.mixed], oracle.report)
        XCTAssertTrue(oracle.report.contains("rows mixed moving=1 rest=0"), oracle.report)
    }

    func testARowCutShortInsideThePictureIsShort() {
        var oracle = GhosttyRowMarkOracle()
        let frame = Self.readings(first: 10, rows: 3) + Self.readings(first: 13, rows: 1, height: 5)
            + Self.readings(first: 14, rows: 3)
        oracle.observe(frame, time: 1, moving: false)
        XCTAssertEqual(oracle.violations.map(\.kind), [.short], oracle.report)
    }

    func testRowsPastTheMarksWrapAroundInOrder() {
        var oracle = GhosttyRowMarkOracle()
        oracle.observe(Self.readings(first: GhosttyRowMarks.rows - 3, rows: 6), time: 1, moving: false)
        XCTAssertTrue(oracle.violations.isEmpty, oracle.report)
    }

    func testTheSimulatedPipelineWritesAMarkOnlyWhenAsked() {
        let plain = SimulatedTmuxServer.Redraw(list: "pipeline_every=1")
        let marked = SimulatedTmuxServer.Redraw(list: "pipeline_every=1,pipeline_marks")
        XCTAssertFalse(plain.pipelineMarks)
        XCTAssertTrue(marked.pipelineMarks)
        XCTAssertEqual(GhosttyRowMarks.escape(row: 0, repaint: 0).components(separatedBy: "48;2;").count, 4)
    }
}
