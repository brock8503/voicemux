import Foundation
import GhosttyKit

/// What the terminal says of the viewport's place across an erase of the history (`ESC[3J`, as a program that
/// repaints itself sends before it prints everything again). The fork keeps that place itself, under the terminal's
/// lock (`remux/keep_place.zig`), and tells the embedder with each scroll state:
///
/// - `pending`: the place's rows aren't printed again yet. The scroll state told is the one from before the erase,
///   at the place kept, and no frame is published meanwhile. A scroll to a position moves the kept place, in the
///   rows' numbers from before the erase; a scroll to the bottom row drops it. How long it lasts isn't the app's to
///   count: inside a synchronized update, as long as the update. Nothing here times it.
/// - Pending that ends with `restores` unchanged is a place dropped (no reprint long enough came): the viewport is
///   at the bottom, and stays there.
/// - `restores` counts the places put back. When it changes, the scroll state told is a restored one: the same
///   rows, in a history printed again whose total and offset may differ.
struct GhosttyKeptPlace: Equatable {
    static let none = GhosttyKeptPlace(pending: false, restores: 0)

    let pending: Bool
    let restores: UInt32

    /// The one place that reads the kit. The pinned kit has no kept place yet, so nothing is pending and nothing
    /// was restored. Once the pin has the fork's `place_pending` and `place_restores`, this returns
    /// `GhosttyKeptPlace(pending: cValue.place_pending, restores: cValue.place_restores)` and nothing else changes.
    static func read(from cValue: ghostty_terminal_surface_interaction_state_s) -> GhosttyKeptPlace {
        _ = cValue
        return .none
    }
}

struct GhosttySurfaceInteractionState: Equatable {
    static let empty = GhosttySurfaceInteractionState(
        scrollState: .empty,
        scrollRoute: .viewport,
        mouseCaptured: false,
        keptPlace: .none
    )

    let scrollState: GhosttySurfaceScrollState
    let scrollRoute: GhosttySurfaceScrollRoute
    let mouseCaptured: Bool
    let keptPlace: GhosttyKeptPlace

    init(cValue: ghostty_terminal_surface_interaction_state_s) {
        scrollState = GhosttySurfaceScrollState(cValue: cValue.scrollbar)
        scrollRoute = GhosttySurfaceScrollRoute(cValue: cValue.route)
        mouseCaptured = cValue.mouse_captured
        keptPlace = .read(from: cValue)
    }

    private init(
        scrollState: GhosttySurfaceScrollState,
        scrollRoute: GhosttySurfaceScrollRoute,
        mouseCaptured: Bool,
        keptPlace: GhosttyKeptPlace
    ) {
        self.scrollState = scrollState
        self.scrollRoute = scrollRoute
        self.mouseCaptured = mouseCaptured
        self.keptPlace = keptPlace
    }

    /// This state with another scroll state and kept place.
    func with(scrollState: GhosttySurfaceScrollState, keptPlace: GhosttyKeptPlace) -> GhosttySurfaceInteractionState {
        GhosttySurfaceInteractionState(
            scrollState: scrollState, scrollRoute: scrollRoute, mouseCaptured: mouseCaptured, keptPlace: keptPlace
        )
    }
}

#if DEBUG
/// For the unit tests, until the pinned kit keeps the place itself: what a terminal that does would say, over the
/// real one's answers.
struct GhosttyKeptPlaceStub: Equatable {
    var place: GhosttyKeptPlace
    /// The scroll state told while pending: the one from before the erase, at the row wanted.
    var pendingState: GhosttySurfaceScrollState?

    func applied(to state: GhosttySurfaceInteractionState) -> GhosttySurfaceInteractionState {
        state.with(scrollState: place.pending ? pendingState ?? state.scrollState : state.scrollState, keptPlace: place)
    }

    /// A scroll to `row` while pending moves the kept place, as the fork's `aim` does; false when the scroll is the
    /// terminal's own: nothing pending, or a row at the bottom, which drops the place.
    mutating func aim(row: UInt64, cellOffset: Double) -> Bool {
        guard place.pending, let state = pendingState else { return false }
        guard row < state.maxRow else {
            place = GhosttyKeptPlace(pending: false, restores: place.restores)
            pendingState = nil
            return false
        }
        pendingState = GhosttySurfaceScrollState(
            total: state.total, offset: row, len: state.len, cellOffset: cellOffset
        )
        return true
    }
}
#endif

/// A surface's reading of its terminal's kept place: every read of the scroll state and every scroll goes through
/// here, so the place told with them is never missed.
@MainActor
struct GhosttyKeptPlaceTracker {
    /// The place as last told.
    private(set) var place = GhosttyKeptPlace.none
    /// A restored scroll state was read and the pane's scroll container hasn't laid out from it yet.
    private var hasUnseenRestore = false
    /// A restored scroll state was read and the frame on screen's rows, numbered before it, aren't dropped yet.
    private var hasStaleFrame = false
    /// A pending place ended with nothing put back, and the surface hasn't heard yet (`takeDrop`).
    private var hasUnseenDrop = false
    /// `place.restores` as the last full clear found it.
    private var restoresAtLastClear: UInt32 = 0
    #if DEBUG
    var stub: GhosttyKeptPlaceStub?
    #endif

    /// The terminal's interaction state now, without taking it.
    func peek(_ control: GhosttyKitControlSurface) -> GhosttySurfaceInteractionState {
        told(control.interactionState())
    }

    mutating func read(_ control: GhosttyKitControlSurface) -> GhosttySurfaceInteractionState {
        take(told(control.interactionState()))
    }

    mutating func scroll(
        _ control: GhosttyKitControlSurface, row: UInt64, cellOffset: Double
    ) -> GhosttySurfaceInteractionState {
        #if DEBUG
        if stub?.aim(row: row, cellOffset: cellOffset) == true { return take(told(control.interactionState())) }
        #endif
        return take(told(control.scrollToPosition(row: row, cellOffset: cellOffset)))
    }

    /// True once after a restored scroll state was read, or the bottom's after a place was dropped: the scroll
    /// container lays out from it.
    mutating func takeRestore() -> Bool {
        defer { hasUnseenRestore = false }
        return hasUnseenRestore
    }

    /// True once after a restored scroll state was read: the frame on screen was drawn before it.
    mutating func takeStaleFrame() -> Bool {
        defer { hasStaleFrame = false }
        return hasStaleFrame
    }

    /// True once after the terminal dropped a pending place: the viewport is at the bottom to stay, and nothing
    /// scrolls it back up by an old count of rows.
    mutating func takeDrop() -> Bool {
        defer { hasUnseenDrop = false }
        return hasUnseenDrop
    }

    /// Whether the terminal keeps or put back a place since the full clear before this one.
    mutating func keepsPlaceOverClear() -> Bool {
        defer { restoresAtLastClear = place.restores }
        return place.pending || place.restores != restoresAtLastClear
    }

    private func told(_ state: GhosttySurfaceInteractionState) -> GhosttySurfaceInteractionState {
        #if DEBUG
        if let stub { return stub.applied(to: state) }
        #endif
        return state
    }

    private mutating func take(_ state: GhosttySurfaceInteractionState) -> GhosttySurfaceInteractionState {
        let restored = state.keptPlace.restores != place.restores
        let dropped = place.pending && !state.keptPlace.pending && !restored
        // Either way the scroll state told now counts rows the frame on screen and the scroll view's offset don't.
        if restored || dropped {
            hasUnseenRestore = true
            hasStaleFrame = true
        }
        if dropped { hasUnseenDrop = true }
        place = state.keptPlace
        return state
    }
}
