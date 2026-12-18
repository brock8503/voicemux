import Foundation
import os

/// Tells main whether a pane's change came after its clear. Main hears of a clear before the chunk holding it is fed
/// (`TmuxSessionController.pump`), and that chunk's own change reaches main right behind it: only output fed in a
/// later chunk can be the reprint that puts a scrolled-up pane's place back. Written on the writer queue, read on
/// main.
final class TmuxClearChangeGate: Sendable {
    private struct State {
        var chunk: UInt64 = 0
        /// The chunk each pane's last clear came in, until output for the pane is fed in a later one.
        var clearedIn: [TmuxPaneID: UInt64] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// A chunk is about to be scanned and fed.
    func beginChunk() {
        state.withLock { $0.chunk &+= 1 }
    }

    /// The chunk being fed clears `panes`.
    func cleared(_ panes: [TmuxPaneID]) {
        state.withLock { state in
            for pane in panes { state.clearedIn[pane] = state.chunk }
        }
    }

    /// Output for `pane` was fed.
    func changed(_ pane: TmuxPaneID) {
        state.withLock { state in
            guard let clearedIn = state.clearedIn[pane], state.chunk > clearedIn else { return }
            state.clearedIn.removeValue(forKey: pane)
        }
    }

    /// Whether output for `pane` was fed after its last clear's chunk; true with no clear on record.
    func changedSinceClear(_ pane: TmuxPaneID) -> Bool {
        state.withLock { $0.clearedIn[pane] == nil }
    }

    /// The pane went or the session ended.
    func forget(_ pane: TmuxPaneID? = nil) {
        state.withLock { state in
            guard let pane else { return state.clearedIn.removeAll() }
            state.clearedIn.removeValue(forKey: pane)
        }
    }
}
