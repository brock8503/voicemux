import UIKit
import XCTest

@testable import VoiceMux

/// A pin going back once output stops (`GhosttyManagedSurface.returnPinIfIdle`), on the tall screen with the
/// composer over the pane's foot, judged by what the pane DREW: the line at the window's top, from the scroll state
/// the frame on screen was drawn at and where the surface's view sits. The place doesn't move at a pin's return, so
/// neither may that line, in the step that sends Ghostty's viewport back (the pinned frame is still on screen) or
/// in any frame after it.
///
/// On the phone the picture sat the slide's rows higher for one frame, about a second after Claude Code's output
/// stopped (`grid.pinReturning` to `grid.pinReturned`, 16 ms apart).
extension TmuxTerminalSessionShutdownDrainTests {
    func testAPinGoingBackDrawsTheSameLineAtTheWindowsTopInEveryFrame() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let savedIdle = GhosttyManagedSurface.pinIdleReturn
        // No timer of the pin's own sends it back: the test does, once, in a step it samples.
        GhosttyManagedSurface.pinIdleReturn = 3600
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 10, coverRows: 3)
        defer {
            GhosttyManagedSurface.pinIdleReturn = savedIdle
            scene.restore()
        }
        try await pinInTheSlidPane(scene)
        scene.sample("pinned")
        let slide = scene.slideRows

        scene.recordsFrames = true
        GhosttyManagedSurface.pinIdleReturn = 0
        surface.returnPinIfIdle()
        XCTAssertNotNil(surface.gridScroll.pinReturnRow, "the pin's return didn't begin, or ended in its own step")
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "Ghostty's viewport didn't go back")
        // What the display commits before the bottom's frame comes: the pinned frame, where the pane now puts it.
        scene.layout()
        scene.sample("returning")
        try await scene.wait(for: "the bottom's frame after the return") {
            surface.gridScroll.pinLiftRows == nil && scene.showsLiveFrame
        }
        scene.sample("returned")
        XCTAssertNotNil(surface.gridScroll.restRows, "the return left no rest in the grid")

        let jumps = scene.jumps()
        XCTAssertTrue(
            jumps.isEmpty,
            "the line at the window's top changed as the pin went back, with a slide of \(slide) rows:\n"
                + jumps.joined(separator: "\n") + "\nall samples:\n" + scene.log
        )
        await fixture.session.shutdown()
    }

    /// A tall pane slid under its cover, a rest 6 rows below the grid's top, and three lines of output: pinned, with
    /// the pin's frame on screen.
    private func pinInTheSlidPane(_ scene: PinReturnScene) async throws {
        let surface = scene.surface
        // The first frame the pane hears of: the rest counts rows pushed into the history from it.
        try await pumpLines(scene.fixture, surface, 1)
        try await scene.wait(for: "a frame drawn at the bottom") { scene.showsLiveFrame }
        let travel = surface.gridScroll.travelRows
        XCTAssertGreaterThanOrEqual(travel, 8, "the tall pane travels too little for a rest of 6 rows")
        XCTAssertGreaterThan(scene.slideRows, 0.5, "the cover slid the pane nothing")

        surface.updateGridScroll { $0.rest(atRows: 6, targetRows: travel) }
        scene.layout()
        XCTAssertGreaterThan(scene.slideRows, 0.5, "the rest in the grid dropped the slide")
        try await pumpLines(scene.fixture, surface, 3)
        try await scene.wait(for: "a frame drawn at the pinned row") { scene.showsPinnedFrame }
        XCTAssertNil(surface.gridScroll.restRows, "a shown pin kept its rest")
    }
}

/// The drain tests' native fixture in a real `GhosttyPaneScrollContainerView` on a tall screen under a cover, and
/// readings of what the pane drew: one where the test asks, and one for each frame the renderer publishes.
@MainActor
final class PinReturnScene {
    typealias Fixture = TmuxTerminalSessionShutdownDrainTests.NativeFixture

    struct Sample {
        var label: String
        /// The row of Ghostty's at the window's top edge, parts of a row counted: the row the frame on screen was
        /// drawn from, plus how far below the surface's top the pane's top is. Nil with no frame to read.
        var top: Double?
        var state: String
    }

    struct TimedOut: Error, CustomStringConvertible {
        var description: String
    }

    let fixture: Fixture
    let surface: GhosttyManagedSurface
    let container: GhosttyPaneScrollContainerView
    let scrollView: UIScrollView
    let cellHeight: CGFloat
    var recordsFrames = false
    private(set) var samples: [Sample] = []
    private let savedScreenBottom = TerminalTopOverscan.screenBottom

    /// Shows `surface` in a container of its own. The screen's bottom edge is `tallRows` above the pane's, so the
    /// pane's grid travels, and `coverRows` of the window's foot are covered, so the pane slides.
    init(fixture: Fixture, surface: GhosttyManagedSurface, tallRows: Int, coverRows: Int) throws {
        self.fixture = fixture
        self.surface = surface
        // The grid fixture takes a travel by hand; the container's frame sets its own.
        surface.updateGridScroll { $0.reset() }
        container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        scrollView = try XCTUnwrap(container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView)
        cellHeight = container.cellHeight(for: surface)
        XCTAssertGreaterThan(cellHeight, 0)
        TerminalTopOverscan.screenBottom = container.bounds.height - CGFloat(tallRows) * cellHeight
        layout()
        XCTAssertLessThan(container.scrollWindowHeight, container.bounds.height - 0.5, "the pane isn't tall")
        container.updateCover(
            height: CGFloat(coverRows) * cellHeight, visibleHeight: container.scrollWindowHeight, hiddenTop: 0,
            changedAt: CACurrentMediaTime()
        )
        layout()
        container.onRendererFrame = { [weak self] in self?.framePublished() }
    }

    /// Takes the container away and puts the screen's bottom edge back.
    func restore() {
        container.onRendererFrame = nil
        container.removeFromSuperview()
        TerminalTopOverscan.screenBottom = savedScreenBottom
        fixture.window.isHidden = true
    }

    func layout() {
        container.setNeedsLayout()
        container.layoutIfNeeded()
    }

    /// The slide, in rows: the scroll view's room past its content's end.
    var slideRows: Double { Double(scrollView.contentInset.bottom / cellHeight) }

    /// The scroll state the frame on the renderer's layer was drawn at.
    var drawnScroll: GhosttySurfaceScrollState? {
        guard let layer = GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer), layer.contents != nil,
              let data = layer.value(forKey: GhosttyFrameRows.layerKey) as? Data
        else { return nil }
        return (try? GhosttyFrameRows(data))?.scroll
    }

    /// Whether the frame on screen was drawn at the terminal's scroll state now, and the pane has heard of it.
    var showsLiveFrame: Bool {
        guard let drawn = drawnScroll, surface.redrawSettleFrame == nil else { return false }
        let state = surface.scrollState
        return drawn.offset == state.offset && drawn.total == state.total && surface.shownFrameScrollState == drawn
    }

    /// Whether a pin's frame is on screen: Ghostty's viewport above its bottom, and a frame drawn there.
    var showsPinnedFrame: Bool {
        let grid = surface.gridScroll
        return grid.pinLiftRows != nil && !grid.pinAwaitsFrame && grid.pinReturnRow == nil
            && surface.scrollState.offset < surface.scrollState.maxRow && showsLiveFrame
    }

    /// Polls main until `condition` holds, for 3 s at most; then fails and throws.
    func wait(for what: String, until condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what): \(stateDescription)")
        throw TimedOut(description: "timed out waiting for \(what)")
    }

    /// Reads what the pane shows now.
    func sample(_ label: String) {
        var top: Double?
        if let drawn = drawnScroll {
            let position = GhosttyPaneScrollGeometry.position(for: drawn)
            let paneTopInSurface = container.convert(CGPoint.zero, to: surface.view).y
            top = Double(position.row) + position.cellOffset + Double(paneTopInSurface / cellHeight)
        }
        samples.append(Sample(label: label, top: top, state: stateDescription))
    }

    /// The samples whose top line isn't the first sample's, each with what placed it.
    func jumps() -> [String] {
        guard let first = samples.first, let expected = first.top else { return ["the first sample read no frame"] }
        return samples.compactMap { sample in
            guard let top = sample.top else { return "\(sample.label): no frame to read (\(sample.state))" }
            guard abs(top - expected) > 0.05 else { return nil }
            return "\(sample.label): row \(Self.rows(top)) at the window's top, \(first.label) showed "
                + "\(Self.rows(expected)) (\(Self.rows(top - expected)) rows) (\(sample.state))"
        }
    }

    var log: String {
        samples.map { "\($0.label): top \($0.top.map(Self.rows) ?? "none") (\($0.state))" }.joined(separator: "\n")
    }

    private func framePublished() {
        if recordsFrames { sample("frame \(samples.count)") }
    }

    private static func rows(_ value: Double) -> String { String(format: "%.2f", value) }

    private var stateDescription: String {
        let grid = surface.gridScroll
        let state = surface.scrollState
        func rows(_ value: UInt64?) -> String { value.map { "\($0)" } ?? "none" }
        let drawn = drawnScroll.map { "\($0.offset)/\($0.maxRow)" } ?? "none"
        let rise = Double(container.convert(CGPoint.zero, to: surface.view).y / cellHeight)
        return "drawn \(drawn) live \(state.offset)/\(state.maxRow) surfaceRise \(Self.rows(rise)) "
            + "lift \(rows(grid.pinLiftRows)) returnRow \(rows(grid.pinReturnRow)) rest \(rows(grid.restRows)) "
            + "travel \(grid.travelRows) slide \(Self.rows(slideRows))"
    }
}
