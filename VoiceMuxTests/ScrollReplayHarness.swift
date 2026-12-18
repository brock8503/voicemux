import UIKit
import XCTest

@testable import VoiceMux

/// Replays a scroll over a pane that clears its screen and history and prints it all again, and records what the
/// pane DREW for a `DrawnPlaceOracle`: the real controller and surface of the drain tests' native fixture, a real
/// `GhosttyPaneScrollContainerView`, and the renderer's own published frames.
///
/// The finger: a real touch can't be made in a unit test, so the drag goes through the container's own scroll view
/// delegate methods (`scrollViewWillBeginDragging`, an offset step that UIKit reports as `scrollViewDidScroll`,
/// `scrollViewDidEndDragging`), with no hook in the app. `UIScrollView.isTracking` and `isDragging` stay false; the
/// container's own "the user is scrolling" flag, set by the drag's start, is what its drag path goes by.
///
/// The picture: every frame the renderer publishes reaches `onRendererFrame` in the main-thread step that put it on
/// screen. No frame is fed by hand. A sample is also taken at each of the finger's steps, since the surface or a
/// held picture can move with no new frame. A sample's place is the scroll state its frame was DRAWN at (the layer's
/// `GhosttyFrameRows.scroll`: offset, part of a row, total), and where the pane's window falls on it from the
/// views' frames. Row k of this pane is `line k + 1`: the fixture prints `line 1` on a new pane's first row, and the
/// reprint homes the cursor, clears and erases the history first, so its `line 1` is row 0 again (Ghostty scrolls a
/// cleared screen into the history only at a shell prompt, which these rows are not). So the offset names the lines.
///
/// The terminal's text is a cross-check only, because it can only be read from the LIVE terminal
/// (`readScreenRowsForTesting`), and not in the frame's own step: a synchronous draw publishes under the renderer's
/// draw lock, where a read of the terminal can deadlock against the renderer's thread (`GhosttyPublishedFrameRows`).
/// It is read a main turn later, and used only when no feed was in flight at the frame and none was sent before
/// the read (`DrawnTextRead`); otherwise the sample's text is `stale`, and the log says so.
///
/// What it cannot see:
/// - Pixels: what a frame drew is taken from the scroll state the renderer says it drew at.
/// - A held picture's own pixels: under a hold the reading is the frame on screen as the hold began, where the held
///   view sits. A picture still fading out after its hold is read as gone.
/// - A real coast. See `beginCoast`.
@MainActor
final class ScrollReplayHarness {
    typealias Fixture = TmuxTerminalSessionShutdownDrainTests.NativeFixture

    /// The lines the drain tests' grid fixture prints (`makeGridFixture`): `line 1` to `line 200`.
    static let lineCount = 200
    static let stepsPerSecond = 60.0

    let fixture: Fixture
    let surface: GhosttyManagedSurface
    let container: GhosttyPaneScrollContainerView
    let scrollView: UIScrollView
    let cellHeight: CGFloat
    private(set) var oracle = DrawnPlaceOracle()

    private struct Frame {
        var scroll: GhosttySurfaceScrollState?
        var problem: String?
        var rows: [String]?
        var read: DrawnTextRead?
    }

    /// Pumps sent to the controller and feeds it finished, the second counted on its queue.
    private final class Feeds: @unchecked Sendable {
        private let lock = NSLock()
        private var counts = (pumped: 0, fed: 0)

        func pump() { lock.withLock { counts.pumped += 1 } }
        func feed() { lock.withLock { counts.fed += 1 } }
        var now: (pumped: Int, fed: Int) { lock.withLock { counts } }
    }

    private struct Pending {
        var sample: DrawnPlaceSample
        var frame: Int?
        var top: CGFloat
        var bottom: CGFloat
    }

    private struct Coast {
        var began: TimeInterval
        var distance: CGFloat
        var done: CGFloat = 0
    }

    struct TimedOut: Error, CustomStringConvertible {
        var description: String
    }

    private var frames: [Frame] = []
    private let feeds = Feeds()
    private var pending: [Pending] = []
    private var lastUnheldFrame: Int?
    private var heldFrame: Int?
    private var fingerRows = 0.0
    private var fingerDown = false
    private var coasting: Coast?
    private var isRecording = false
    private var startedAt = CACurrentMediaTime()
    private let savedScreenBottom = TerminalTopOverscan.screenBottom
    private var isTornDown = false

    /// Shows `surface` in a container of its own in the fixture's window. `tallRows` makes the screen tall: the
    /// screen's bottom edge is put that many rows above the pane's, so the pane runs past it and its last rows are
    /// reached by the tall grid's travel (`GhosttyPaneScrollGeometry.gridTravel`).
    init(fixture: Fixture, surface: GhosttyManagedSurface, tallRows: Int? = nil) throws {
        self.fixture = fixture
        self.surface = surface
        // The grid fixture takes a travel by hand; the container's first frame sets its own.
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
        if let tallRows {
            TerminalTopOverscan.screenBottom = container.bounds.height - CGFloat(tallRows) * cellHeight
            container.setNeedsLayout()
            container.layoutIfNeeded()
        }
        container.onRendererFrame = { [weak self] in self?.framePublished() }
        noteFrame()
    }

    /// Whether the pane runs past the screen's bottom edge, and the rows its grid travels there.
    var isTall: Bool { container.scrollWindowHeight < container.bounds.height - 0.5 }
    var gridTravelRows: Int { Int(surface.gridScroll.travelRows) }

    // MARK: The finger

    /// Scrolls `rows` up from the followed bottom and lets go there, as a drag that ends with no coast, waits for
    /// the frame drawn at that rest, and starts the recording from it: the oracle's origin.
    func rest(rowsAboveBottom rows: Double) async throws {
        try await wait(for: "a frame drawn at the pane's bottom") { self.showsLiveFrame }
        container.scrollViewWillBeginDragging(scrollView)
        scrollView.contentOffset.y -= CGFloat(rows) * cellHeight
        container.scrollViewDidEndDragging(scrollView, willDecelerate: false)
        try await wait(for: "a frame drawn at the rest") { self.showsLiveFrame }
        pending = []
        oracle = DrawnPlaceOracle()
        fingerRows = 0
        startedAt = CACurrentMediaTime()
        isRecording = true
        sample(.tick)
    }

    /// The finger comes down and the drag begins (`scrollViewWillBeginDragging`), without moving yet.
    func beginDrag() {
        fingerDown = true
        container.scrollViewWillBeginDragging(scrollView)
        sample(.tick)
    }

    /// The finger moves `rows` toward older lines at `pointsPerSecond`, a step a display frame; negative `rows`
    /// move it back toward newer ones. The default is the slow drag of the phone's recording, well under the scroll
    /// matrix's slowest 400.
    func drag(rows: Double, pointsPerSecond: Double = 80) async throws {
        let step = CGFloat(pointsPerSecond / Self.stepsPerSecond)
        let direction: CGFloat = rows < 0 ? -1 : 1
        var left = CGFloat(abs(rows)) * cellHeight
        while left > 0.001 {
            move(points: direction * min(step, left))
            left -= step
            try await tick()
        }
    }

    /// Time passes with the finger where it is: down and still, or lifted.
    func stay(seconds: Double) async throws {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end { try await tick() }
    }

    /// The finger lifts with no coast (`scrollViewDidEndDragging(willDecelerate: false)`): the scroll rests.
    func endDrag() {
        container.scrollViewDidEndDragging(scrollView, willDecelerate: false)
        fingerDown = false
        sample(.tick)
    }

    // MARK: The pane's program

    /// The program repaints: ONE `%output` chunk with a synchronized update that homes the cursor, clears the screen,
    /// erases the history and prints `lines` again, as the wire delivers the dashboard's
    /// `ESC[?2026h ESC[H ESC[2J ESC[3J rows ESC[?2026l`. Nothing is drained after it: main hears of the clear
    /// beside the feed, as on the phone. Marks the moment `clear`. `lines` may end past the fixture's 200, for a
    /// reprint with more or fewer rows, but starts at 1: row k must stay `line k + 1` for the offsets to name lines.
    func feedClearAndReprint(lines: ClosedRange<Int> = 1...ScrollReplayHarness.lineCount) {
        XCTAssertEqual(lines.lowerBound, 1, "the reprint's first row must be line 1")
        let rows = lines.map { "line \($0)" + #"\015\012"# }.joined()
        let chunk = #"%output %0 \033[?2026h\033[H\033[2J\033[3J"# + rows + #"\033[?2026l"# + "\n"
        mark("clear")
        feeds.pump()
        fixture.session.controller.pump(Data(chunk.utf8)) { [feeds] in feeds.feed() }
    }

    /// Names this moment for the oracle's windows (`DrawnPlaceOracle.window(from:seconds:)`).
    func mark(_ name: String) {
        oracle.mark(name, at: CACurrentMediaTime() - startedAt)
    }

    // MARK: The recording

    /// Ends the recording and gives the oracle every sample, each read against the frame it showed.
    func finish() async -> DrawnPlaceOracle {
        isRecording = false
        // The last frames' text is read a main turn after they were published.
        for _ in 0..<3 { try? await Task.sleep(for: .milliseconds(20)) }
        for entry in pending { oracle.record(resolved(entry)) }
        pending = []
        return oracle
    }

    /// Takes the container away, puts the screen's bottom edge back and shuts the session down. Safe to call twice.
    func tearDown() async {
        guard !isTornDown else { return }
        isTornDown = true
        isRecording = false
        container.onRendererFrame = nil
        container.removeFromSuperview()
        TerminalTopOverscan.screenBottom = savedScreenBottom
        fixture.window.isHidden = true
        await fixture.session.shutdown()
    }

    /// Polls main until `condition` holds, for 3 s at most; then fails and throws.
    func wait(for what: String, until condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)")
        throw TimedOut(description: "timed out waiting for \(what)")
    }

    // MARK: Private

    /// Whether the frame on screen was drawn at the terminal's scroll state now, with no picture held over it.
    private var showsLiveFrame: Bool {
        guard let frame = frames.last, surface.redrawSettleFrame == nil else { return false }
        return frame.scroll?.offset == surface.scrollState.offset && frame.scroll?.total == surface.scrollState.total
    }

    private func move(points: CGFloat) {
        // Relative, as a pan's translation is: a fix that rewrites the offset under the finger is carried on from.
        scrollView.contentOffset.y -= points
        fingerRows += Double(points / cellHeight)
    }

    private func tick() async throws {
        sample(.tick)
        try await Task.sleep(for: .milliseconds(Int(1000 / Self.stepsPerSecond)))
    }

    private func framePublished() {
        noteFrame()
        if isRecording { sample(.frame) }
    }

    /// Notes the frame on the renderer's layer: the scroll state it was drawn at, now, and the feeds so far. Its
    /// text is read a main turn later (this step may be inside the renderer's draw lock), as a cross-check.
    private func noteFrame() {
        let layer = GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer)
        let data = layer?.value(forKey: GhosttyFrameRows.layerKey) as? Data
        var frame = Frame(scroll: data.flatMap { try? GhosttyFrameRows($0) }?.scroll)
        if layer?.contents == nil {
            frame.scroll = nil
            frame.problem = "the renderer's layer shows no picture"
        } else if frame.scroll == nil {
            frame.problem = "the frame carried no scroll state"
        }
        frames.append(frame)
        let index = frames.count - 1
        if surface.redrawSettleFrame == nil { lastUnheldFrame = index }
        guard frame.scroll != nil else { return }
        let atFrame = feeds.now
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.readText(ofFrame: index, feedsAtFrame: atFrame) }
        }
    }

    private func readText(ofFrame index: Int, feedsAtFrame: (pumped: Int, fed: Int)) {
        guard !isTornDown, let scroll = frames[index].scroll else { return }
        let read = DrawnTextRead(
            pumpedAtFrame: feedsAtFrame.pumped, fedAtFrame: feedsAtFrame.fed, pumpedAtRead: feeds.now.pumped
        )
        frames[index].read = read
        // Stale text is not read at all: nothing can take it for the frame's.
        guard read.isFresh else { return }
        frames[index].rows = surface.readScreenRowsForTesting(drawnAt: scroll)
    }

    /// Records where the pane's window falls on the picture now: on the surface's view, or on the held picture's
    /// while one stands in for it, which shows the frame that was on screen as its hold began.
    private func sample(_ source: DrawnPlaceSample.Source) {
        guard isRecording else { return }
        let held = surface.redrawSettleFrame != nil
        if !held {
            heldFrame = nil
        } else if heldFrame == nil {
            heldFrame = lastUnheldFrame
        }
        let view: UIView = held ? container.redrawSettleImageView : surface.view
        let sample = DrawnPlaceSample(
            time: CACurrentMediaTime() - startedAt, finger: fingerRows, fingerDown: fingerDown, held: held,
            source: source, reading: .unreadable("the sample was never read")
        )
        pending.append(Pending(
            sample: sample, frame: held ? heldFrame : frames.indices.last,
            top: container.convert(CGPoint.zero, to: view).y,
            bottom: container.pictureBottom(in: view, window: container.scrollWindowHeight)
        ))
    }

    /// The sample, placed by the scroll state its frame was drawn at, with the text's cross-check.
    private func resolved(_ entry: Pending) -> DrawnPlaceSample {
        var sample = entry.sample
        guard let index = entry.frame else {
            sample.reading = .unreadable("no frame was on screen")
            return sample
        }
        let frame = frames[index]
        guard let scroll = frame.scroll else {
            sample.reading = .unreadable(frame.problem ?? "the frame carried no scroll state")
            return sample
        }
        // A frame scrolled part of a row draws its first row that much above the surface's top.
        let position = GhosttyPaneScrollGeometry.position(for: scroll)
        let frameTop = Double(position.row) + position.cellOffset
        let first = frameTop + Double(entry.top / cellHeight)
        let last = frameTop + Double(entry.bottom / cellHeight)
        sample.reading = DrawnPlaceOracle.reading(firstRow: first, lastRow: last)
        guard let read = frame.read else {
            sample.text = .unread("the frame's text was never read")
            return sample
        }
        sample.text = DrawnPlaceOracle.textCheck(
            rows: frame.rows, offset: Int(position.row), firstRow: first, lastRow: last, read: read
        )
        sample.textTop = DrawnPlaceOracle.textTop(
            rows: frame.rows, offset: Int(position.row), firstRow: first, lastRow: last, read: read
        )
        if sample.text == .blank { sample.reading = .blank }
        return sample
    }
}

// MARK: The coast

extension ScrollReplayHarness {
    /// The finger lifts at `pointsPerSecond` toward older lines and the scroll coasts: `scrollViewWillEndDragging`
    /// with that velocity, whose resting offset the container sets, then
    /// `scrollViewDidEndDragging(willDecelerate: true)`.
    ///
    /// The limit: UIKit decelerates only after a real touch, so `UIScrollView.isDecelerating` stays false and no
    /// UIKit animation runs. `coast(seconds:)` plays the deceleration itself, offset step by offset step on
    /// UIKit's curve (`DecelerationRate.normal`, 0.998 a millisecond) to the resting offset the container chose.
    /// The scenario still means something: to the app this is a coast (the finger is up, the drag hasn't rested,
    /// `scrollViewDidScroll` keeps coming and only `scrollViewDidEndDecelerating` ends it), which is the state the
    /// phone's momentum clears arrive in. What it cannot show is a fix that stops a real coast by writing the
    /// offset under UIKit's animation: here the steps go on whatever the app writes.
    func beginCoast(pointsPerSecond: Double) {
        let rate = Double(UIScrollView.DecelerationRate.normal.rawValue)
        let perMillisecond = pointsPerSecond / 1000
        var target = CGPoint(x: 0, y: scrollView.contentOffset.y - CGFloat(perMillisecond * rate / (1 - rate)))
        container.scrollViewWillEndDragging(
            scrollView, withVelocity: CGPoint(x: 0, y: -perMillisecond), targetContentOffset: &target
        )
        container.scrollViewDidEndDragging(scrollView, willDecelerate: true)
        fingerDown = false
        oracle.note("coast: played by the harness, not UIKit deceleration")
        coasting = Coast(began: CACurrentMediaTime(), distance: scrollView.contentOffset.y - target.y)
        sample(.tick)
    }

    /// The coast begun by `beginCoast` runs for `seconds`.
    func coast(seconds: Double) async throws {
        let rate = Double(UIScrollView.DecelerationRate.normal.rawValue)
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end, var coast = coasting {
            let milliseconds = (CACurrentMediaTime() - coast.began) * 1000
            let reached = coast.distance * CGFloat(1 - pow(rate, milliseconds))
            move(points: reached - coast.done)
            coast.done = reached
            coasting = coast
            try await tick()
        }
    }

    /// The coast comes to rest where it was heading (`scrollViewDidEndDecelerating`).
    func endCoast() {
        guard let coast = coasting else { return }
        move(points: coast.distance - coast.done)
        coasting = nil
        container.scrollViewDidEndDecelerating(scrollView)
        sample(.tick)
    }
}
