import XCTest
@testable import VoiceMux

/// The pipeline dashboard's repaint (`SimulatedTmuxServer.pipelineRepaintParts`) as a phone receives it: in the
/// parts `pipeline_split` names, with `pipeline_rows` rows, the bytes unchanged when they are joined again.
final class SimulatedTmuxPipelineSplitTests: XCTestCase {
    typealias Redraw = SimulatedTmuxServer.Redraw

    private func server(_ list: String) -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.redraw = Redraw(list: list)
        return tmux
    }

    /// What each part carries after its `%output %0 ` header, without its newline.
    private func payloads(_ parts: [String]) -> [String] {
        parts.map { part in
            XCTAssertTrue(part.hasPrefix("%output %0 "), part)
            XCTAssertTrue(part.hasSuffix("\n"), part)
            return String(part.dropFirst("%output %0 ".count).dropLast())
        }
    }

    func testTheItemsReadTheirValues() {
        XCTAssertEqual(Redraw(list: "pipeline_split=3").pipelineSplit, 3)
        XCTAssertNil(Redraw(list: "pipeline_split=1").pipelineSplit, "one part is no split")
        XCTAssertNil(Redraw(list: "pipeline_split=x").pipelineSplit)
        XCTAssertEqual(Redraw(list: "pipeline_gap=40").pipelineGap, .milliseconds(40))
        XCTAssertNil(Redraw(list: "pipeline_gap=0").pipelineGap)
        XCTAssertEqual(Redraw(list: "pipeline_rows=113").pipelineRows, 113)
        XCTAssertNil(Redraw(list: "pipeline_rows=-2").pipelineRows)
    }

    func testWithoutTheItemsTheRepaintIsOnePartOfTheUsualRows() {
        let tmux = server("pipeline_every=2")
        XCTAssertEqual(tmux.pipelineRepaintParts(4), [tmux.pipelineRepaint(4)])
        XCTAssertTrue(tmux.pipelineRepaint(4).contains("pipe line 97 "))
        XCTAssertFalse(tmux.pipelineRepaint(4).contains("pipe line 98 "))
    }

    func testPipelineRowsSetsHowManyRowsARepaintPaints() {
        let repaint = server("pipeline_every=2,pipeline_rows=113").pipelineRepaint(0)
        XCTAssertTrue(repaint.contains("pipe line 112 "))
        XCTAssertFalse(repaint.contains("pipe line 113 "))
    }

    func testASplitRepaintJoinsToTheSameBytesAtRowBoundaries() {
        let tmux = server("pipeline_every=2,pipeline_split=3,pipeline_rows=113")
        let parts = payloads(tmux.pipelineRepaintParts(1))
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts.joined(), payloads([tmux.pipelineRepaint(1)]).first)
        XCTAssertTrue(parts[0].hasPrefix(SimulatedTmuxServer.beginSynchronizedUpdate + "\\033[H\\033[2J\\033[3J"))
        XCTAssertTrue(parts[2].hasSuffix(SimulatedTmuxServer.endSynchronizedUpdate))
        for part in parts.dropFirst() {
            // A row of its own: CR LF, then the row, bold on every third.
            let row = part.dropFirst("\\015\\012".count)
            XCTAssertTrue(part.hasPrefix("\\015\\012"), part)
            XCTAssertTrue(row.hasPrefix("pipe line ") || row.hasPrefix("\\033[1mpipe line "), part)
        }
    }

    func testTheFirstPartFitsTheScreenSoTheHistoryIsEmptyAfterIt() {
        let parts = payloads(server("pipeline_every=2,pipeline_split=2,pipeline_rows=113").pipelineRepaintParts(0))
        XCTAssertEqual(parts[0].components(separatedBy: "\\015\\012").count, 56)
    }

    func testMorePartsThanRowsGivesARowEach() {
        let parts = server("pipeline_every=2,pipeline_split=9,pipeline_rows=4").pipelineRepaintParts(0)
        XCTAssertEqual(parts.count, 4)
    }
}
