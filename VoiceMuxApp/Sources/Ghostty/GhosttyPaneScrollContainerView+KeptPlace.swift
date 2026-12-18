import UIKit

/// The finger's place as the terminal puts a kept place back (`GhosttyKeptPlace`): the rows have new numbers, so
/// the scroll view's offset, which counts rows from the history's top, moves to the same rows in the new numbers,
/// with whatever the finger moved since the terminal was last told.
struct GhosttyPlaceRebase: Equatable {
    /// The position the terminal was last asked for, in the rows' numbers before the place was put back; nil when
    /// none was sent.
    let sent: GhosttyPaneScrollPosition?
    /// The scroll view's offset as the restored scroll state was read.
    let contentOffsetY: CGFloat
    let cellHeight: CGFloat

    /// The offset that shows `restored`, where the terminal put the place it was last asked for, moved on by what
    /// the offset is past that place: a finger's move not yet sent, a bounce past the top, a pin's lift.
    func contentOffsetY(
        restored: GhosttySurfaceScrollState, maxContentOffsetY: CGFloat, gridTravel: CGFloat
    ) -> CGFloat {
        let place = GhosttyPaneScrollGeometry.contentOffsetY(
            for: restored, cellHeight: cellHeight, maxContentOffsetY: maxContentOffsetY, gridTravel: gridTravel
        )
        guard let sent, cellHeight.isFinite, cellHeight > 0, contentOffsetY.isFinite else { return place }
        return place + contentOffsetY - (CGFloat(sent.row) + CGFloat(sent.cellOffset)) * cellHeight
    }
}

/// Under a finger or a coast the scroll view's offset is the place, and the terminal's viewport is set from it. The
/// terminal keeps that place across an erase of the history by itself; this is where the offset follows it.
extension GhosttyPaneScrollContainerView {
    /// The scroll state the document is laid out from: the terminal's, or mid-drag the frame on screen's while it
    /// shows the bottom (`GhosttyPaneScrollGeometry.dragState`).
    func documentState(of surface: GhosttyManagedSurface) -> GhosttySurfaceScrollState {
        guard isActiveViewportScrollInteraction else { return surface.scrollState }
        return GhosttyPaneScrollGeometry.dragState(
            live: surface.scrollState, shownFrame: surface.shownFrameScrollState, laidOut: laidOutDocumentState
        )
    }

    /// The finger's place before the document is laid out from a restored scroll state.
    func placeRebase(of surface: GhosttyManagedSurface) -> GhosttyPlaceRebase {
        GhosttyPlaceRebase(
            sent: lastSentViewportScrollPosition, contentOffsetY: scrollView.contentOffset.y,
            cellHeight: cellHeight(for: surface)
        )
    }

    /// Lays the document out at `contentSize`, from the restored scroll state, and moves the offset onto the
    /// restored place in it. Both in one programmatic step: a document that shrank under the offset would have the
    /// scroll view pull the offset in by itself, and that isn't the finger asking for another row. Only the offset
    /// is set: `setContentOffset(_:animated:)` would end a coast.
    func apply(_ rebase: GhosttyPlaceRebase, to surface: GhosttyManagedSurface, contentSize: CGSize) {
        let state = surface.scrollState
        let offsetY = rebase.contentOffsetY(
            restored: state, maxContentOffsetY: max(0, contentSize.height - max(scrollWindowHeight, 1)),
            gridTravel: gridTravel(for: surface) ?? 0
        )
        let moved = offsetY - scrollView.contentOffset.y
#if DEBUG
        noteScrollTraceRebase(rebase, on: surface, contentSize: contentSize, result: offsetY)
#endif
        withProgrammaticScrollSynchronization {
            synchronizeContentSize(contentSize)
            scrollView.contentOffset.y = offsetY
        }
        lastSentViewportScrollPosition = GhosttyPaneScrollGeometry.position(for: state)
        VoiceMuxLog.debug(.terminal, "pane.rebased", [
            "rows": rebase.cellHeight > 0 ? String(format: "%.1f", moved / rebase.cellHeight) : "none",
            "total": Int(state.total), "coasting": scrollView.isDecelerating
        ])
    }
}

#if DEBUG
extension GhosttyPaneScrollContainerView {
    /// Probe (`GhosttyScrollTrace`): a rebase as computed (`reb`: the restored place's offset, the offset read, the
    /// row last sent, the cell height, the document's end and the result), then the offset set from it.
    func noteScrollTraceRebase(
        _ rebase: GhosttyPlaceRebase, on surface: GhosttyManagedSurface, contentSize: CGSize, result: CGFloat
    ) {
        guard GhosttyScrollTrace.isEnabled else { return }
        let restored = surface.scrollState
        let maxOffsetY = max(0, contentSize.height - max(scrollWindowHeight, 1))
        let place = GhosttyPaneScrollGeometry.contentOffsetY(
            for: restored, cellHeight: rebase.cellHeight, maxContentOffsetY: maxOffsetY,
            gridTravel: gridTravel(for: surface) ?? 0
        )
        func text(_ value: CGFloat) -> String { GhosttyScrollTrace.text(value) }
        GhosttyScrollTrace.note(
            "reb",
            "place=\(text(place)) y=\(text(rebase.contentOffsetY))"
                + " sentRow=\(rebase.sent.map { Int($0.row) } ?? -1) sentCell=\(text(rebase.sent?.cellOffset ?? -1))"
                + " ch=\(text(rebase.cellHeight)) max=\(text(maxOffsetY)) doc=\(text(contentSize.height))"
                + " result=\(text(result)) \(GhosttyScrollTrace.text(restored))"
        )
        GhosttyScrollTrace.noteSet("rebase", from: scrollView.contentOffset.y, to: result)
    }
}

/// Probe, for one UI test run (`VOICEMUX_UI_TEST_SCROLL_TRACE=1`, read at `terminal.scrollTrace`): what moved the
/// pane's scroll offset around a full clear, a line an event: milliseconds since the trace began, a tag, numbers.
/// It keeps the last `capacity` events, and after a full clear arms it only `afterArm` more, so the clear and the
/// drag after it stay in it. Numbers only: no terminal text.
@MainActor
final class GhosttyScrollTrace {
    static let shared = GhosttyScrollTrace()
    static let isEnabled = ProcessInfo.processInfo.environment["VOICEMUX_UI_TEST_SCROLL_TRACE"] == "1"
    /// `VOICEMUX_UI_TEST_SCROLL_TRACE_ALL=1`: the whole run, unarmed, each line at its media time (the place probe's).
    private static let keepsAll = ProcessInfo.processInfo.environment["VOICEMUX_UI_TEST_SCROLL_TRACE_ALL"] == "1"
    private static let capacity = keepsAll ? 6000 : 2000
    private static let afterArm = 1800

    private let start = CACurrentMediaTime()
    private var lines: [String] = []
    private var remaining: Int?
    private var dropped = 0
    private var lastByTag: [String: String] = [:]

    /// The trace, a line an event, then how many events came after it was full.
    var text: String { (lines + ["dropped=\(dropped)"]).joined(separator: "\n") }

    static func note(_ tag: String, _ detail: @autoclosure () -> String) {
        guard isEnabled else { return }
        shared.append(tag, detail())
    }

    /// Notes `detail` under `tag` when `key` isn't the one last noted under it; true when it was noted.
    @discardableResult
    static func noteChange(_ tag: String, key: String, _ detail: @autoclosure () -> String) -> Bool {
        guard isEnabled, shared.lastByTag[tag] != key else { return false }
        shared.lastByTag[tag] = key
        shared.append(tag, detail())
        return true
    }

    /// An offset our code sets, by call site.
    static func noteSet(_ site: String, from old: CGFloat, to new: CGFloat) {
        note("set", "s=\(site) from=\(text(old)) to=\(text(new))")
    }

    /// A full clear came: the next `afterArm` events are kept, and nothing after them.
    static func arm() {
        guard isEnabled, !keepsAll else { return }
        shared.remaining = afterArm
    }

    static func text(_ value: Double) -> String { String(format: "%.1f", value) }

    static func text(_ state: GhosttySurfaceScrollState) -> String {
        "st=\(state.offset)/\(state.total)/\(state.len)+\(text(state.cellOffset))"
    }

    private func append(_ tag: String, _ detail: String) {
        if let remaining {
            guard remaining > 0 else { return dropped += 1 }
            self.remaining = remaining - 1
        }
        let now = CACurrentMediaTime()
        let time = Self.keepsAll ? String(format: "%.3f", now) : "\(Int((now - start) * 1000))"
        lines.append("\(time) \(tag) \(detail)")
        if lines.count > Self.capacity { lines.removeFirst(lines.count - Self.capacity) }
    }
}
#endif
