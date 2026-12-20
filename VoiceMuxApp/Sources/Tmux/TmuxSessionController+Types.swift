import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    enum SessionState: Equatable, Sendable {
        case detached(DetachReason?)
        case attaching
        case syncing
        case ready
        case closed(CloseReason)
    }

    enum DetachReason: Equatable, Sendable {
        case serverExited(String?)
        case channelAborted
        case outOfMemory
        case transportClosed
        /// The keepalive closed the connection: it went quiet and didn't answer a probe.
        case keepaliveTimeout
        /// The network path changed and the connection didn't answer the check that followed.
        case pathChanged
        /// tmux refused to attach: the server doesn't have the session.
        case sessionEnded
    }

    enum CloseReason: Equatable, Sendable {
        case unsupportedVersion(String)
    }

    struct WindowInfo: Equatable, Identifiable, Sendable {
        let id: TmuxWindowID
        let name: String
        let active: Bool
        let zoomed: Bool
        let width: UInt32
        let height: UInt32
        let activePaneID: TmuxPaneID?
    }

    struct PaneInfo: Equatable, Identifiable, Sendable {
        enum Phase: Equatable, Sendable {
            case hydrating
            case live
        }

        let id: TmuxPaneID
        let windowID: TmuxWindowID
        let x: UInt32
        let y: UInt32
        let width: UInt32
        let height: UInt32
        /// tmux's own size for the pane, which its grid takes: the cell above, or the window while it's zoomed, less a
        /// `pane-border-status` line.
        let columns: UInt32
        let rows: UInt32
        let currentCommand: String
        let currentPath: String
        let phase: Phase
    }

    struct TopologySnapshot: Equatable, Sendable {
        let sessionName: String
        let windows: [WindowInfo]
        let panes: [PaneInfo]
        let activeWindowID: TmuxWindowID?
    }

    enum Request: Equatable, Sendable {
        case newWindow
        case renameWindow
        case splitPane
        case closePane
        case closeWindow
        case selectWindow
        case selectPane
        case zoomPane
        case resizePane
        case copyMode
        case setClientSize
        case sendInput
        case joinPane
        case moveWindow
        case swapWindow
        case selectLayout
        case renamePane
    }

    /// tmux's built-in layouts, by the names `select-layout` takes.
    enum LayoutPreset: String, CaseIterable, Sendable {
        case evenHorizontal = "even-horizontal"
        case evenVertical = "even-vertical"
        case mainHorizontal = "main-horizontal"
        case mainVertical = "main-vertical"
        case tiled
    }

    enum SplitDirection: Sendable {
        case left
        case right
        case up
        case down
    }

    /// Where a controller keeps its panes' kitty uploads on the phone: the cache, and the saved server they come
    /// through. The tmux server and session come with the attach (`TmuxServerIdentity`); with none, nothing is kept.
    struct KittyImageKeeping: Sendable {
        let cache: KittyImageDiskCache
        let serverID: UUID
        /// The server's address, host and port: part of the cache's scope, hashed before it is written.
        let host: String
    }

    struct ClientSize: Sendable, Equatable {
        let cols: UInt32
        let rows: UInt32

        var controlViewport: TmuxControlViewport? {
            guard let columns = UInt16(exactly: cols),
                  let rows = UInt16(exactly: rows),
                  columns > 0,
                  rows > 0
            else { return nil }
            return TmuxControlViewport(
                columns: columns,
                rows: rows,
                pixelWidth: 0,
                pixelHeight: 0
            )
        }
    }

    enum StartError: Error {
        case invalidInitialGrid
        case alreadyStarted
        case creationFailed(ghostty_tmux_result_e)
    }

    enum SurfaceRegistrationError: Error {
        case clientUnavailable
        case paneUnknown
        case alreadyRegistered
    }

    enum PaneCurrentDirectoryError: LocalizedError, Equatable, Sendable {
        case sessionUnavailable
        /// The connection to tmux was lost; the session goes on in tmux.
        case connectionLost
        case paneUnavailable
        case commandSkipped
        case commandFailed(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .sessionUnavailable:
                return "The terminal session is no longer available."
            case .connectionLost:
                return "The connection to the tmux server was lost."
            case .paneUnavailable:
                return "The originating terminal pane is no longer available."
            case .commandSkipped:
                return "tmux did not execute the current-directory query."
            case .commandFailed(let detail):
                return detail.isEmpty
                    ? "tmux could not resolve the terminal's current directory."
                    : detail
            case .invalidResponse:
                return "tmux returned an invalid current directory."
            }
        }
    }

    struct Callbacks: Sendable {
        var onState: @Sendable (SessionState) -> Void = { _ in }
        var onTopology: @Sendable (TopologySnapshot) -> Void = { _ in }
        var onPaneRemoved: @Sendable (TmuxPaneID) -> Void = { _ in }
        var onPaneTerminal: @Sendable (RetainedPaneTerminal) -> Void = { _ in }
        /// A pane's output cleared its screen and history (`TmuxClearScanner`), found at the instant given, before
        /// that output is fed.
        var onPaneCleared: @Sendable (TmuxPaneID, ContinuousClock.Instant) -> Void = { _, _ in }
        /// The output that cleared a pane (`onPaneCleared`) is fed: Ghostty moved its viewport to the bottom already.
        var onPaneClearFed: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// Main has run what the feed of a chunk clearing these panes sent (`TmuxSessionController.isClearUnheard`).
        var onPaneClearsCaughtUp: @Sendable ([TmuxPaneID]) -> Void = { _ in }
        /// A pane's output cleared its alternate screen (`TmuxClearScanner.clearsOnAlternateScreen`): a full-screen
        /// program begins a repaint, found before that output is fed.
        var onPaneClearedOnAlternateScreen: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// A full-screen program's repaint after its clear reached the pane's bottom
        /// (`TmuxClearScanner.repaintsReachingBottom`), found before that output is fed: its screen is whole.
        var onPaneRepaintReachedBottom: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// tmux paused a pane (`%pause`), found before that output is fed: the client recaptures it, which can rewrite
        /// its history in place.
        var onPanePaused: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// tmux continued a paused pane (`%continue`), which the client's recapture of it ends with, once the output
        /// that continues it has been fed: the recapture is in the pane's terminal.
        var onPaneContinued: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// The first output of a pane since tmux made it its window's active one (`TmuxSwitchOutputScanner`), found
        /// before it is fed: its program's redraw for the size the switch gave it begins.
        var onPaneSwitchOutput: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// Kitty image uploads and deletes the panes' output finished (`TmuxKittyUploadScanner`), before that output
        /// is fed, for the phone's own copy (`KittyImageDiskCache`). Called on the controller's queue, not main.
        var onKittyUploads: @Sendable ([TmuxKittyUploadScanner.Event]) -> Void = { _ in }
        /// A pane's synchronized output ran past `renderHoldTimeout` and is ended at the first instant given, before
        /// the pane's renderer is woken to draw what it kept back. The second is when the block began, as the
        /// controller first saw it held: the pane's total freeze counts from there.
        var onPaneRenderHoldTimedOut: @Sendable (TmuxPaneID, ContinuousClock.Instant, ContinuousClock.Instant) -> Void =
            { _, _, _ in }
        /// A pane's output ended a synchronized update it began (not the timeout), at the instant given, as that
        /// output was fed; sent after that output's change.
        var onPaneRenderHoldEnded: @Sendable (TmuxPaneID, ContinuousClock.Instant) -> Void = { _, _ in }
        /// A pane's synchronized update opened (true) or closed (false): its end, the timeout or a clear hold's
        /// release. Open, the pane's output is a picture half drawn, so main lays the pane out by none of it.
        var onPaneSynchronizedUpdate: @Sendable (TmuxPaneID, Bool) -> Void = { _, _ in }
        var onActivePaneChanged: @Sendable (TmuxPaneID) -> Void = { _ in }
        var onPaneSurfaceFailed: @Sendable (TmuxPaneID, TerminalSurfaceHandle?) -> Void = { _, _ in }
        var onRequestFailed: @Sendable (Request) -> Void = { _ in }
        /// A format this client subscribed to with `refresh-client -B` has a new value: its name and value.
        var onSubscriptionChanged: @Sendable (String, String) -> Void = { _, _ in }
        /// Input with a carriage return, Enter, went to a pane: its shell may have run a command.
        var onEnterSent: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// tmux said a session on the server was made or killed, by anyone (`%sessions-changed`).
        var onSessionsChanged: @Sendable () -> Void = {}
        /// tmux renamed the session this client is attached to, by anyone (`%session-renamed`): its new name.
        var onSessionRenamed: @Sendable (String) -> Void = { _ in }
    }

    /// Pointer values cross actor boundaries only as opaque native identities.
    struct TerminalSurfaceHandle: @unchecked Sendable, Equatable {
        let value: ghostty_terminal_surface_t

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.value == rhs.value
        }
    }

    enum KittyDonorStep {
        case carried(ghostty_tmux_result_e, images: UInt64, bytes: UInt64)
        case skipped(String)
        /// This controller never made a client; its predecessor, if it has one, holds the uploads.
        case neverConnected(TmuxSessionController?)
    }

    /// What tmux says of one pane, asked as the current-directory query is asked.
    enum PaneQuery: Sendable {
        case currentDirectory
        case currentCommand

        var format: String {
            switch self {
            case .currentDirectory: "#{pane_current_path}"
            case .currentCommand: "#{pane_current_command}"
            }
        }
    }
}
