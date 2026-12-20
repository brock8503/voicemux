#if DEBUG
import UIKit

/// The scroll soak's per-frame probe (`VOICEMUX_UI_TEST_SCROLL_PROBE=1`): every display frame it reads the focused
/// pane's picture (`GhosttyPaneScrollContainerView.scrollFrameForTesting`) and gives it to a
/// `GhosttyScrollFrameOracle`, whose report the UI tests read from `terminal.scroll.oracle`.
///
/// What the user sees, not what the terminal holds: while a frame is held over the pane, or a synchronized update
/// keeps the terminal from drawing, the picture stays the one before. The keyboard coming or going counts as the user
/// moving the picture, and a change of the pane's size or rows as a reflow, each for a moment after.
@MainActor
final class GhosttyScrollFrameProbe: NSObject {
    private(set) static var isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SCROLL_PROBE"] == "1"
    private(set) static var shared = GhosttyScrollFrameProbe()

    /// For an in-process test's next launch (`TestReset`): reads the switch again, and starts from a new probe.
    static func reloadForInProcessTests() {
        shared.displayLink?.invalidate()
        shared = GhosttyScrollFrameProbe()
        isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SCROLL_PROBE"] == "1"
    }

    /// How long after the keyboard starts to move, or the user taps something that moves the picture, the user is
    /// still moving it.
    static let keyboardMoveSpan = 0.8
    /// How long after the pane changes size its picture may move as a reflow.
    static let reflowSpan = 1.0

    private var oracle = GhosttyScrollFrameOracle()
    private var displayLink: CADisplayLink?
    private var source: (() -> GhosttyPaneScrollContainerView?)?
    /// The last picture the screen showed, kept over holds.
    private var shown: GhosttyScrollFrame?
    private var keyboardMovedAt = -Double.infinity
    private var reflowedAt = -Double.infinity
    private var lastLayout: String?
    private var lastTick: Double?
    /// Whether the user was scrolling at the last frame read, for a frame the scroll probe can't read.
    private var wasMoving = false

    /// Starts reading `source`'s pane every frame; once, whoever asks first.
    func start(_ source: @escaping () -> GhosttyPaneScrollContainerView?) {
        self.source = source
        guard Self.isEnabled, displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification,
                     UIResponder.keyboardWillChangeFrameNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves), name: name, object: nil)
        }
    }

    /// The oracle's report so far (`GhosttyScrollFrameOracle.report`), with every violation's window filled as far as
    /// the frames go.
    var report: String {
        var copy = oracle
        copy.finish()
        // The frames' times are the media clock's; this pairs it with the wall clock, to find a frame in a recording.
        let clock = String(format: "clock media=%.3f wall=%.3f", CACurrentMediaTime(), Date().timeIntervalSince1970)
        let rows = GhosttyPresentedRowsProbe.isEnabled ? "\n" + GhosttyPresentedRowsProbe.shared.report : ""
        return copy.report + rows + "\n" + clock
    }

    @objc private func keyboardMoves() {
        keyboardMovedAt = CACurrentMediaTime()
    }

    /// The user did something that moves the picture by design, such as tapping the scroll-to-bottom button: the
    /// frames for a moment after count as theirs.
    func noteUserAction() {
        keyboardMovedAt = CACurrentMediaTime()
    }

    /// A span's start moved on by a gap between two frames longer than `stall`, when the span was still running at the
    /// first of them; otherwise as it was.
    nonisolated static func startPastStall(_ start: Double, span: Double, from last: Double, to now: Double) -> Double {
        let gap = now - last
        guard gap > stall, last - start < span else { return start }
        return start + gap
    }

    /// A gap between frames longer than this is a stall.
    nonisolated static let stall = 0.1

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        guard let container = source?() else { return }
        let read = container.scrollFrameForTesting(time: now)
        // The rows probe reads the screen every frame, those whose rows the terminal can't say (after a clear) too.
        let moving = read.map { $0.frame.touching || $0.frame.decelerating } ?? wasMoving
        wasMoving = moving
        GhosttyPresentedRowsProbe.shared.read(container, time: now, moving: moving)
        guard let read else { return }
        if read.layout != lastLayout {
            if lastLayout != nil { reflowedAt = now }
            lastLayout = read.layout
        }
        var frame = read.frame
        if frame.held || !read.hasPicture, let shown {
            // The screen still shows the picture before.
            frame.topLine = shown.topLine
            frame.fromTop = shown.fromTop
            frame.region = shown.region
            frame.blankRows = shown.blankRows
            frame.visibleRows = shown.visibleRows
            frame.alternateTopRow = shown.alternateTopRow
        } else if !read.hasPicture {
            return
        }
        // A stall of the main thread (the keyboard coming up on a slow simulator) draws no frames; its time doesn't
        // use up a span that was running, so the move it held back still counts as the user's.
        if let lastTick {
            keyboardMovedAt = Self.startPastStall(keyboardMovedAt, span: Self.keyboardMoveSpan, from: lastTick, to: now)
            reflowedAt = Self.startPastStall(reflowedAt, span: Self.reflowSpan, from: lastTick, to: now)
        }
        lastTick = now
        frame.userMoving = now - keyboardMovedAt < Self.keyboardMoveSpan
        frame.reflowing = now - reflowedAt < Self.reflowSpan
        shown = frame
        oracle.observe(frame, eventNumber: VoiceMuxLogTestTap.shared.lastNumber)
    }
}
#endif

#if DEBUG
/// The rows of the frame on screen, with what goes with them (the viewport's offset), for the scroll soak's probe. Ghostty's terminal has rows before its renderer draws
/// them, so rows read at the probe's tick run ahead of the picture. They're read once per published frame instead, at
/// the first read after it (`rows`). The publish itself never reads (`framePublished`): a synchronous draw publishes
/// under the renderer's draw lock, and a read of the terminal there can deadlock against the renderer's thread.
///
/// A kit that sends each frame's scroll state with it (`GhosttyFrameRows.scroll`) says which rows the frame drew; the
/// read is given it, to read those rows by their numbers rather than the terminal's newer viewport.
struct GhosttyPublishedFrameRows<Rows> {
    private var shown: Rows?
    private var isStale = true
    private var drawnAt: GhosttySurfaceScrollState?

    /// The renderer published a frame, drawn at `scroll` when the kit says: the next read takes its rows.
    mutating func framePublished(scroll: GhosttySurfaceScrollState? = nil) {
        isStale = true
        drawnAt = scroll
    }

    /// The rows of the frame on screen: `read`'s, given the frame's scroll state, once after each published frame
    /// (and before the first, for a frame already on screen as the watch began). None while the screen shows no
    /// frame (`hasPicture` false, a renderer layer with no contents yet): the terminal's rows then are no picture's,
    /// and the read waits for one.
    mutating func rows(hasPicture: Bool = true, read: (GhosttySurfaceScrollState?) -> Rows?) -> Rows? {
        guard hasPicture else { return nil }
        if isStale {
            shown = read(drawnAt)
            isStale = false
        }
        return shown
    }

    /// Whether the rows a frame drew at `frame` still have the numbers they had, so reading them by number now
    /// (`live` is the terminal's state now) reads that frame's rows. Rows dropped off the history's top renumber the
    /// rest: a full scrollback drops a whole page as a line arrives, and a clear drops it all, either way taking the
    /// total down below the frame's. Then the frame's rows are unknown, not guessed.
    static func rowsKeepTheirNumbers(drawnAt frame: GhosttySurfaceScrollState, now live: GhosttySurfaceScrollState) -> Bool {
        live.total >= frame.total
    }
}
#endif
