import Foundation
import GhosttyKit
import OSLog

private func decodeTmuxString(_ bytes: ghostty_tmux_bytes_s) -> String {
    guard let pointer = bytes.ptr, bytes.len > 0 else { return "" }
    return String(
        decoding: UnsafeBufferPointer(start: pointer, count: bytes.len),
        as: UTF8.self
    )
}

/// Why a tmux command sent through `TmuxSessionController.run(_:)` failed.
enum TmuxCommandError: LocalizedError, Equatable, Sendable {
    case sessionUnavailable
    /// The connection to tmux was lost; the session goes on in tmux, and a reconnect attaches to it again.
    case connectionLost
    case paneUnavailable
    /// The command can't go out as exactly one command with one reply: it was
    /// empty or only a comment, or held a line break or a `;` that would start
    /// a second command.
    case invalidCommand
    /// tmux answered with an error (a `%error` reply); the associated text is tmux's message.
    case commandFailed(String)
    /// tmux didn't take the command, skipped it, or sent a reply that isn't one. Not tmux refusing the
    /// command, so a caller can tell an old tmux's `%error` from a client that failed.
    case commandUnanswered(String)

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable:
            return "The tmux session is no longer available."
        case .connectionLost:
            return "The connection to the tmux server was lost."
        case .paneUnavailable:
            return "That pane is not in the current tmux session."
        case .invalidCommand:
            return "A tmux command must be one non-empty command on a single line."
        case .commandFailed(let detail):
            return detail.isEmpty ? "tmux reported an error." : detail
        case .commandUnanswered(let detail):
            return detail
        }
    }
}

/// Queue-confined host for Ghostty's sans-I/O tmux control client.
///
/// The SSH transport owns the wire. This type owns protocol parsing, copied
/// topology, command correlation, canonical pane-terminal handoff, and the
/// borrowed renderer handles used to notify retained pane surfaces directly.
/// Every libghostty call for one client runs on `queue`.
final class TmuxSessionController: @unchecked Sendable {
    /// For Instruments: each client size sent to tmux, next to the redraw holds and Ghostty's frame signposts.
    private static let signposter = OSSignposter(subsystem: "io.github.brock8503.voicemux", category: .pointsOfInterest)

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

    /// One retained reference to ControlClient's canonical pane terminal.
    /// Ownership transfers from the writer queue to MainActor exactly once.
    final class RetainedPaneTerminal: @unchecked Sendable {
        let paneID: TmuxPaneID
        let handle: ghostty_terminal_t

        fileprivate init(paneID: TmuxPaneID, handle: ghostty_terminal_t) {
            self.paneID = paneID
            self.handle = handle
        }

        deinit {
            ghostty_terminal_release(handle)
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
        var onActivePaneChanged: @Sendable (TmuxPaneID) -> Void = { _ in }
        var onPaneSurfaceFailed: @Sendable (TmuxPaneID, TerminalSurfaceHandle?) -> Void = { _, _ in }
        var onRequestFailed: @Sendable (Request) -> Void = { _ in }
        /// A format this client subscribed to with `refresh-client -B` has a new value: its name and value.
        var onSubscriptionChanged: @Sendable (String, String) -> Void = { _, _ in }
        /// Input with a carriage return, Enter, went to a pane: its shell may have run a command.
        var onEnterSent: @Sendable (TmuxPaneID) -> Void = { _ in }
        /// tmux said a session on the server was made or killed, by anyone (`%sessions-changed`).
        var onSessionsChanged: @Sendable () -> Void = {}
    }

    /// Pointer values cross actor boundaries only as opaque native identities.
    struct TerminalSurfaceHandle: @unchecked Sendable, Equatable {
        let value: ghostty_terminal_surface_t

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.value == rhs.value
        }
    }

    private enum NavigationIntent {
        case pane(TmuxPaneID)
        case window(TmuxWindowID, preferredPaneID: TmuxPaneID?)
        case zoom(TmuxPaneID, desired: Bool, byUser: Bool)
    }

    private enum OutstandingRequest {
        case action(Request, topologyRevisionAtSubmission: UInt64)
        /// A command VoiceMux sends on its own whose failure is still the
        /// request's; the topology need not show it before navigation goes on.
        case unsettledAction(Request)
        case viewportClaim
        case paneCurrentDirectory(
            PaneQuery,
            @Sendable (Result<String, PaneCurrentDirectoryError>) -> Void
        )
        case trackedInput(@Sendable (Bool) -> Void)
        case commandReply(@Sendable (Result<String, TmuxCommandError>) -> Void)
        case zoomMarks
        case zoomReadback(TmuxWindowID)
    }

    /// A window's newest zoom command line that tmux hasn't answered yet.
    private struct ZoomInFlight {
        let lastToken: UInt64
        /// A line still unanswered for the window may have claimed its zoom.
        let mayClaim: Bool
        /// Whether the window is zoomed once tmux has run every line sent for
        /// it, if one of them sets its zoom.
        let endsZoomed: Bool?
    }

    let queue: DispatchQueue

    private let callbacks: Callbacks
    /// Whose zooms this client marks on their windows; nil records none.
    private let zoomOwner: TmuxZoomOwner?
    private let zoomCommands: TmuxZoomCommands
    /// The multi-pane zoom default; nil until it is first set, and again once
    /// VoiceMux's zooms are released, applying none.
    private var zoomDefault: TmuxMultipaneZoomDefaultPolicy?
    /// The windows whose zoom is VoiceMux's, as tmux last read their zoom and
    /// mark back. Nothing sent changes it until its reply says so.
    private var ownedZoomWindowIDs: Set<TmuxWindowID> = []
    /// The zoom each window ends with by the default's lines sent before the
    /// attach's choices reply, which may undo a user's earlier pinch.
    private var defaultZoomsBeforeChoices: [TmuxWindowID: Bool]? = [:]
    private var zoomsInFlight: [TmuxWindowID: ZoomInFlight] = [:]
    private var didQueryZoomMarks = false
    private var client: ghostty_tmux_client_t?
    /// The client, after `shutdown`, while a reconnect's controller may still take its kitty uploads
    /// (`takeKittyImages`). Nothing else reads it: it is fed nothing and sends nothing.
    private var clientKeptForSuccessor: ghostty_tmux_client_t?
    /// Whether this controller ever made its client, so a successor tells one that never connected (whose own
    /// predecessor still has the uploads) from one whose client is gone.
    private var madeClient = false
    /// The tmux server and session the transport attached to, which a successor's must match to take the uploads.
    private var attachedServer: TmuxServerIdentity?
    /// Frees a kept client the successor never came for (`kittyDonorHoldLimit`).
    private var kittyDonorHoldTimer: DispatchSourceTimer?
    private let kittyDonorHoldLimit: DispatchTimeInterval
    /// Guards `kittyPredecessor`, `kittyDonorClaims` and `isHeldForSuccessor`, which a successor's init and its
    /// writer queue reach as well as this controller's.
    private let kittyDonorLock = NSLock()
    /// The controller a reconnect replaces. tmux keeps no passthrough data, so the kitty images its panes were sent
    /// are taken from its client as this one starts, for this client's panes to send again as they hydrate. Held
    /// (with a claim on it) until then, so its client outlives its own shutdown; when it never made a client (a
    /// reconnect replaced before it connected), the uploads are still its own predecessor's, which it holds in turn.
    private var kittyPredecessor: TmuxSessionController?
    /// Successors that may still take this controller's uploads.
    private var kittyDonorClaims = 0
    /// `shutdown` ran while claimed, so the client and the predecessor are kept until the last claim goes.
    private var isHeldForSuccessor = false
    private var state: SessionState = .detached(nil)
    private var topology: TopologySnapshot?
    /// This client's rename of its session: tmux's `%session-renamed` never reaches the topology GhosttyKit
    /// reports, so while GhosttyKit still says `from` the topology carries `to`, as the title and the composer's
    /// drafts need. GhosttyKit's topology has no session id, so `windowIDs`, the renamed session's windows (tmux
    /// numbers windows across the server), stand in for it: a session that shares none of them is another one,
    /// even one named `from`. Cleared once GhosttyKit reports another session or another name.
    private var sessionRename: SessionRename?

    private struct SessionRename {
        let from: String
        let to: String
        var windowIDs: Set<TmuxWindowID>
    }
    private var clientSize: ClientSize?
    private var retainedPaneIDs: Set<TmuxPaneID> = []
    private var surfacesByPaneID: [TmuxPaneID: TerminalSurfaceHandle] = [:]
    /// Each pane's broken passthroughs as last logged, so each new break logs once.
    private var loggedPassthroughBreaks: [TmuxPaneID: UInt32] = [:]
    /// Finds the full clears in the bytes `pump` feeds, across its chunks.
    private var clearScanner = TmuxClearScanner()
    private var switchOutputScanner = TmuxSwitchOutputScanner()
    private var pauseScanner = TmuxPauseScanner()
    private var kittyUploadScanner = TmuxKittyUploadScanner()
    /// Finds the windows tmux closes, which GhosttyKit's client keeps until it lists them again.
    private var windowCloseScanner = TmuxWindowCloseScanner()
    /// Finds tmux saying the server's sessions changed, which GhosttyKit's client leaves alone.
    private var sessionsChangedScanner = TmuxSessionsChangedScanner()
    /// Closed windows whose `%window-add`, which has the client list the windows again, waits for a line's start
    /// outside a reply.
    private var pendingWindowRelists: [TmuxWindowID] = []
    /// Takes other programs' sequences out of the panes' passthroughs before anything reads the stream.
    private var passthroughFilter = TmuxPassthroughFilter()
    /// What the filter took out of each pane since it was last logged, and when that was.
    private var passthroughCutsToLog: [TmuxPaneID: (cuts: TmuxPassthroughFilter.Cuts, since: ContinuousClock.Instant?)] = [:]
    private let kittyImageKeeping: KittyImageKeeping?
    /// The kept uploads' scope for this attach, once its tmux server and session are known.
    private var kittyCacheScope: KittyImageCacheScope?
    /// Where the fed stream stands, so a kept upload goes in only between tmux's own lines.
    private var lineFraming = TmuxControlLineFraming()
    /// Kept uploads read back for panes that show them missing, waiting for a line's start outside a reply.
    private var pendingKittyRestores: [PendingKittyRestore] = []

    /// Kept uploads waiting to be fed for a pane, and who hears which pictures didn't come back once they are.
    private struct PendingKittyRestore {
        let pane: TmuxPaneID
        let uploads: [KittySavedUpload]
        /// The pictures with no kept copy, reported as missing with any of `uploads` that can't be fed.
        let unrestored: Set<UInt32>
        let finish: (Set<UInt32>) -> Void

        func fail() { finish(unrestored.union(uploads.map(\.imageID))) }
    }
    private var requestsByToken: [UInt64: OutstandingRequest] = [:]
    private var deferredNavigationIntent: NavigationIntent?
    private var successfulMutationRequiredAfterRevision: UInt64?
    private var viewportClaimAwaitingTopology = false
    private var topologyRevision: UInt64 = 0
    /// Whether the client is taking a chunk from tmux (`pump`): the topologies it reports then wait for the next
    /// other action or the chunk's end (`pendingTopology`).
    private var isFeeding = false
    /// The last topology of a run of them in one chunk, not yet on main. tmux 3.8's `select-pane -Z` unzooms the
    /// window, selects the pane and zooms it again in one write, and main drew the split between for a frame.
    private var pendingTopology: PendingTopology?
    private var outboundSink: (@Sendable (Data) -> Void)?
    private var shuttingDown = false
    /// Panes whose program holds their drawing (synchronized output), each with the hold it was last seen to begin
    /// and when that hold times out.
    private var renderHolds: [TmuxPaneID: RenderHold] = [:]
    /// Each pane's count of the holds its output began, as last reported, to tell when one began and ended between
    /// two reports.
    private var renderHoldGenerations: [TmuxPaneID: UInt64] = [:]
    private var renderHoldTimer: DispatchSourceTimer?
    /// The active pane's changes reach main at most once a display frame.
    private lazy var paneChangeCoalescer = TmuxPaneChangeCoalescer(queue: queue) { [callbacks] paneID in
        callbacks.onActivePaneChanged(paneID)
    }
    private let renderHoldTimeout: DispatchTimeInterval

    /// The "Predict typing" setting, applied to each client as it is created.
    private var predictsTyping = true
    private var rttEstimator = TmuxRttEstimator()
    /// The round trip last given to the client, which predicts only at 30 ms or more.
    private var pushedRttMilliseconds: UInt32?
    /// When each send-keys timed for the round trip was sent, by its token.
    private var roundTripStarts: [UInt64: ContinuousClock.Instant] = [:]
    private let roundTripClock = ContinuousClock()
    private var predictionExpiry = TmuxPredictionExpiry()
    private var predictionExpiryTimer: DispatchSourceTimer?

    private struct RenderHold {
        let generation: UInt64
        /// When the controller first saw the hold: the block's begin, which the pane's total freeze counts from.
        let began: ContinuousClock.Instant
        let deadline: DispatchTime
    }

    /// A program that never ends its synchronized output would freeze its pane. Ghostty's own process runtime ends a
    /// hold after one second; Ink's reprint of a long history over tmux can take longer, and a hold cut off shows
    /// the rest of it being drawn, so the pane holds its frame over that rest (`onPaneRenderHoldTimedOut`).
    static let defaultRenderHoldTimeout: DispatchTimeInterval = .milliseconds(2500)

    /// History rows captured for each pane when it attaches (tmux keeps 2,000 by default; users raise it).
    static let historyLineLimit = 5_000
    /// Bytes of scrollback each pane's terminal keeps. Ghostty counts page memory, about 9 bytes a cell whatever
    /// the text (4 MB held 5,443 rows of 83 columns), so 6 MB keeps about 8,000 rows at 83 columns and 5,500 at 120:
    /// the captured history with room for what streams in after. 7 panes are at most 42 MB.
    static let maxScrollbackBytes = 6 * 1024 * 1024
    /// The longest a replaced controller keeps its client for a successor that hasn't taken its kitty uploads: the
    /// client holds its panes' terminals (each `maxScrollbackBytes` at most) and their uploads (32 MiB each at most).
    static let defaultKittyDonorHoldLimit: DispatchTimeInterval = .seconds(600)

    init(
        callbacks: Callbacks,
        zoomOwner: TmuxZoomOwner? = nil,
        kittyImageSource: TmuxSessionController? = nil,
        kittyImageKeeping: KittyImageKeeping? = nil,
        queue: DispatchQueue = DispatchQueue(label: "voicemux.tmux.session.writer"),
        renderHoldTimeout: DispatchTimeInterval = TmuxSessionController.defaultRenderHoldTimeout,
        kittyDonorHoldLimit: DispatchTimeInterval = TmuxSessionController.defaultKittyDonorHoldLimit
    ) {
        self.callbacks = callbacks
        kittyImageSource?.claimKittyDonor()
        kittyPredecessor = kittyImageSource
        self.kittyImageKeeping = kittyImageKeeping
        self.kittyDonorHoldLimit = kittyDonorHoldLimit
        self.zoomOwner = zoomOwner
        zoomCommands = TmuxZoomCommands(owner: zoomOwner)
        self.queue = queue
        self.renderHoldTimeout = renderHoldTimeout
    }

    deinit {
        assert(client == nil, "TmuxSessionController deinit without shutdown()")
        assert(clientKeptForSuccessor == nil, "TmuxSessionController deinit while kept for a successor")
    }

    func setOutboundSink(_ sink: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in
            outboundSink = sink
        }
    }

    /// Drain every operation already admitted to the writer queue, ask tmux to
    /// end this control client, then close the outbound boundary so link
    /// teardown cannot discard those bytes. Returns whether the request reached
    /// the sink; tmux then flushes the client's pending output and closes the
    /// channel.
    func finishOutboundEndingClient() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                _ = drainOutbound()
                var requestedClientExit = false
                if let client, outboundSink != nil, !shuttingDown {
                    // The reply is never read: the link stops feeding this
                    // controller once teardown starts.
                    let (result, _) = enqueueCommandTokenOnWriter(
                        TmuxControlClientExit.command,
                        client: client
                    )
                    requestedClientExit = result == GHOSTTY_TMUX_RESULT_OK && drainOutbound() > 0
                }
                outboundSink = nil
                continuation.resume(returning: requestedClientExit)
            }
        }
    }

    /// Construct the native client only after transport.start has opened the
    /// control channel. A viewport reported while the transport was opening
    /// becomes the native initial grid and its sole startup refresh-client.
    func start(
        initialSize: ClientSize,
        serverIdentity: TmuxServerIdentity? = nil,
        completion: @escaping @Sendable (Result<Void, StartError>) -> Void
    ) {
        queue.async { [self] in
            guard client == nil, !madeClient, !shuttingDown else {
                completion(.failure(.alreadyStarted))
                return
            }
            let startupSize = clientSize ?? initialSize
            guard let columns = UInt16(exactly: startupSize.cols),
                  let rows = UInt16(exactly: startupSize.rows),
                  columns > 0,
                  rows > 0
            else {
                completion(.failure(.invalidInitialGrid))
                return
            }
            clientSize = startupSize

            var config = ghostty_tmux_client_config_new()
            config.userdata = Unmanaged.passUnretained(self).toOpaque()
            config.action_cb = { userdata, action in
                guard let userdata, let action else { return }
                let controller = Unmanaged<TmuxSessionController>
                    .fromOpaque(userdata).takeUnretainedValue()
                controller.handleAction(action.pointee)
            }
            config.history_line_limit_is_set = true
            config.history_line_limit = Self.historyLineLimit
            config.max_scrollback = Self.maxScrollbackBytes
            config.initial_columns = columns
            config.initial_rows = rows

            var created: ghostty_tmux_client_t?
            let result = ghostty_tmux_client_new(&config, &created)
            guard result == GHOSTTY_TMUX_RESULT_OK, let created else {
                completion(.failure(.creationFailed(result)))
                return
            }
            client = created
            madeClient = true
            attachedServer = serverIdentity
            if let kittyImageKeeping, let serverIdentity {
                kittyCacheScope = KittyImageCacheScope(
                    serverID: kittyImageKeeping.serverID, host: kittyImageKeeping.host, server: serverIdentity
                )
            }
            takeKittyImages(into: created)
            applyPrediction(to: created)
            publishState(.attaching)
            completion(.success(()))
        }
    }

    /// Takes the replaced controller's kitty uploads before any pane of `created` hydrates, from the first
    /// controller back along the reconnects that made a client: one replaced before it connected passes its
    /// predecessor's on. Only from a client of the same tmux server and session: another server's panes of the same
    /// ids could show a different picture under the same number. Every way it takes none is logged.
    private func takeKittyImages(into created: ghostty_tmux_client_t) {
        preconditionOnWriterQueue()
        guard var source = kittyDonorLock.withLock({ kittyPredecessor }) else { return }
        defer { releaseKittyPredecessor() }
        var hops = 0
        while true {
            let step = source.kittyDonorStep(carryingInto: created, attachedTo: attachedServer, from: queue)
            switch step {
            case .carried(let result, let images, let bytes):
                if result == GHOSTTY_TMUX_RESULT_OK {
                    VoiceMuxLog.info(.reconnect, "kittyImages.carried", ["images": images, "bytes": bytes, "hops": hops])
                } else {
                    VoiceMuxLog.warning(.reconnect, "kittyImages.carryFailed", ["result": result.rawValue, "hops": hops])
                }
                return
            case .skipped(let reason):
                VoiceMuxLog.warning(.reconnect, "kittyImages.carrySkipped", ["reason": reason, "hops": hops])
                return
            case .neverConnected(let predecessor):
                guard let predecessor else {
                    VoiceMuxLog.warning(.reconnect, "kittyImages.carrySkipped", ["reason": "no_client", "hops": hops])
                    return
                }
                source = predecessor
                hops += 1
            }
        }
    }

    private enum KittyDonorHold {
        case none
        case held
        case alreadyHeld
    }

    enum KittyDonorStep {
        case carried(ghostty_tmux_result_e, images: UInt64, bytes: UInt64)
        case skipped(String)
        /// This controller never made a client; its predecessor, if it has one, holds the uploads.
        case neverConnected(TmuxSessionController?)
    }

    /// On this controller's writer queue (the caller's, `callerQueue`, waits): gives `target` this controller's
    /// kitty uploads when its client, live or kept, is of the same server and session as `server`.
    private func kittyDonorStep(
        carryingInto target: ghostty_tmux_client_t,
        attachedTo server: TmuxServerIdentity?,
        from callerQueue: DispatchQueue
    ) -> KittyDonorStep {
        let step = { [self] () -> KittyDonorStep in
            guard madeClient else {
                return .neverConnected(kittyDonorLock.withLock { kittyPredecessor })
            }
            guard let from = client ?? clientKeptForSuccessor else { return .skipped("source_freed") }
            guard let server, let attachedServer else { return .skipped("server_unknown") }
            guard server == attachedServer else { return .skipped("server_changed") }
            var images: UInt64 = 0
            var bytes: UInt64 = 0
            let result = ghostty_tmux_client_carry_kitty_images(target, from, &images, &bytes)
            return .carried(result, images: images, bytes: bytes)
        }
        return queue === callerQueue ? step() : queue.sync(execute: step)
    }

    /// A successor may take this controller's uploads: its client stays past `shutdown` until the successor lets go.
    private func claimKittyDonor() {
        kittyDonorLock.withLock { kittyDonorClaims += 1 }
    }

    /// A successor took the uploads, or ended without: the last one's going frees a client kept for them.
    private func releaseKittyDonorClaim() {
        let release = kittyDonorLock.withLock { () -> Bool in
            kittyDonorClaims = max(0, kittyDonorClaims - 1)
            return kittyDonorClaims == 0 && isHeldForSuccessor
        }
        if release {
            queue.async { [self] in releaseClientKeptForSuccessor(expired: false) }
        }
    }

    private func releaseKittyPredecessor() {
        let predecessor = kittyDonorLock.withLock { () -> TmuxSessionController? in
            defer { kittyPredecessor = nil }
            return kittyPredecessor
        }
        predecessor?.releaseKittyDonorClaim()
    }

    /// Frees the client `shutdown` kept, and lets go of this controller's own predecessor. When `expired`, no
    /// successor came for the uploads within `kittyDonorHoldLimit`.
    private func releaseClientKeptForSuccessor(expired: Bool) {
        preconditionOnWriterQueue()
        let wasHeld = kittyDonorLock.withLock { () -> Bool in
            defer { isHeldForSuccessor = false }
            return isHeldForSuccessor
        }
        guard wasHeld else { return }
        kittyDonorHoldTimer?.cancel()
        kittyDonorHoldTimer = nil
        if expired {
            VoiceMuxLog.warning(.reconnect, "kittyImages.donorExpired", ["kept": clientKeptForSuccessor != nil])
        }
        if let kept = clientKeptForSuccessor {
            let result = ghostty_tmux_client_free(kept)
            assert(result == GHOSTTY_TMUX_RESULT_OK, "ghostty_tmux_client_free failed: \(result)")
        }
        clientKeptForSuccessor = nil
        releaseKittyPredecessor()
    }

    func transportClosed(_ reason: DetachReason = .transportClosed) {
        queue.async { [self] in
            guard !shuttingDown else { return }
            VoiceMuxLog.warning(.ssh, "transport.closed", ["reason": "\(reason)", "state": "\(state)"])
            let isLost = Self.losesConnection(reason)
            failOutstandingPaneDirectoryQueries(with: isLost ? .connectionLost : .sessionUnavailable)
            failOutstandingCommandReplies(with: isLost ? .connectionLost : .sessionUnavailable)
            failOutstandingTrackedInput()
            deferredNavigationIntent = nil
            successfulMutationRequiredAfterRevision = nil
            viewportClaimAwaitingTopology = false
            if case .closed = state { return }
            // The client already ended for a reason of its own, such as tmux's
            // %exit; the channel closing after it is part of that ending, not a
            // lost connection to reconnect.
            if case .detached(.some) = state { return }
            publishState(.detached(reason))
        }
    }

    /// Publish an intentional attachment stop without classifying it as a
    /// transport failure. Link teardown itself stays silent because it is
    /// also used by startup-failure cleanup and session shutdown.
    func attachmentStopped() {
        queue.async { [self] in
            guard !shuttingDown else { return }
            failOutstandingPaneDirectoryQueries(with: .sessionUnavailable)
            failOutstandingCommandReplies()
            failOutstandingTrackedInput()
            deferredNavigationIntent = nil
            successfulMutationRequiredAfterRevision = nil
            viewportClaimAwaitingTopology = false
            guard case .closed = state else {
                publishState(.detached(nil))
                return
            }
        }
    }

    func shutdown(completion: @escaping @Sendable () -> Void = {}) {
        queue.async { [self] in
            shuttingDown = true
            outboundSink = nil
            let directoryQueries = outstandingPaneDirectoryQueries()
            let commandReplies = outstandingCommandReplies()
            let trackedInputCompletions = outstandingTrackedInputCompletions()
            requestsByToken.removeAll()
            directoryQueries.forEach { $0(.failure(.sessionUnavailable)) }
            commandReplies.forEach { $0(.failure(.sessionUnavailable)) }
            trackedInputCompletions.forEach { $0(false) }
            failPendingKittyRestores()
            deferredNavigationIntent = nil
            successfulMutationRequiredAfterRevision = nil
            viewportClaimAwaitingTopology = false
            topology = nil
            clientSize = nil
            endRenderHoldTracking()
            paneChangeCoalescer.stop()
            _ = stopPredictionExpiry()
            roundTripStarts.removeAll()
            retainedPaneIDs.removeAll()
            assert(surfacesByPaneID.isEmpty, "terminal surfaces must unregister before client free")
            surfacesByPaneID.removeAll()
            // A reconnect's controller may still take this one's kitty uploads: the client waits for it, fed nothing.
            let hold = kittyDonorLock.withLock { () -> KittyDonorHold in
                if isHeldForSuccessor { return .alreadyHeld }
                guard kittyDonorClaims > 0 else { return .none }
                isHeldForSuccessor = true
                return .held
            }
            switch hold {
            case .alreadyHeld:
                break
            case .held:
                clientKeptForSuccessor = client
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + kittyDonorHoldLimit)
                timer.setEventHandler { [weak self] in self?.releaseClientKeptForSuccessor(expired: true) }
                timer.resume()
                kittyDonorHoldTimer = timer
            case .none:
                if let client {
                    let result = ghostty_tmux_client_free(client)
                    assert(result == GHOSTTY_TMUX_RESULT_OK, "ghostty_tmux_client_free failed: \(result)")
                }
                releaseKittyPredecessor()
            }
            client = nil
            DispatchQueue.main.async(execute: completion)
        }
    }

    #if DEBUG
    /// For the unit tests: whether `shutdown` kept this controller's client for a successor's kitty carry.
    var isKeepingClientForSuccessorForTesting: Bool {
        queue.sync { clientKeptForSuccessor != nil }
    }

    /// Rehydrates a live pane the way the control client does after a resize it can't follow.
    func refreshPaneForTesting(_ paneID: TmuxPaneID) {
        queue.async { [self] in
            guard let client, !shuttingDown else { return }
            _ = ghostty_tmux_client_refresh_pane(client, paneID.rawValue)
        }
    }
    #endif

    /// tmux's word on panes' screens, for the clear scanner: a clear on the alternate screen is a full-screen
    /// program's repaint, not Ink's. It follows the output's own switches; this covers a program already running
    /// when the client attached.
    func seedClearScannerAlternateScreens(_ flags: [TmuxPaneID: Bool]) {
        queue.async { [self] in clearScanner.seedAlternateScreens(flags) }
    }

    func pump(_ received: Data) {
        let enqueuedAt = GhosttyRuntimeTrace.perfStart()
        queue.async { [self, received] in
            guard let client, !shuttingDown else { return }
            let applyStart = GhosttyRuntimeTrace.perfStart()
            let data = passthroughFilter.filter(received)
            logPassthroughCuts()
            guard !data.isEmpty else { return }
            // Main hears of a clear before the chunk is fed, so it takes the pane's frame before the renderer can
            // draw the cleared screen.
            let cleared = clearScanner.scan(data)
            let alternateClears = clearScanner.clearsOnAlternateScreen
            for paneID in alternateClears {
                VoiceMuxLog.debug(.terminal, "pane.clearOnAlternateScreen", ["pane": paneID.rawValue])
            }
            let wholeRepaints = clearScanner.repaintsReachingBottom
            for paneID in wholeRepaints {
                VoiceMuxLog.debug(.terminal, "pane.repaintReachedBottom", ["pane": paneID.rawValue])
            }
            if !alternateClears.isEmpty || !wholeRepaints.isEmpty {
                DispatchQueue.main.async {
                    for paneID in alternateClears { self.callbacks.onPaneClearedOnAlternateScreen(paneID) }
                    for paneID in wholeRepaints { self.callbacks.onPaneRepaintReachedBottom(paneID) }
                }
            }
            if !cleared.isEmpty {
                let scannedAt = ContinuousClock.now
                DispatchQueue.main.async { for paneID in cleared { self.callbacks.onPaneCleared(paneID, scannedAt) } }
            }
            if let paneID = switchOutputScanner.scan(data) {
                DispatchQueue.main.async { self.callbacks.onPaneSwitchOutput(paneID) }
            }
            let paused = pauseScanner.scan(data)
            if !paused.isEmpty {
                // tmux dropped these panes' output from here until the recapture, kitty uploads included: the log
                // tells a picture lost to a pause from one lost some other way.
                for paneID in paused {
                    VoiceMuxLog.info(.tmux, "pane.paused", ["pane": paneID.rawValue])
                    passthroughFilter.forget(paneID)
                    // tmux sends nothing more of the pane until the client resumes it, so nothing after the pause
                    // in this chunk is the pane's.
                    clearScanner.followTmux(paneID)
                }
                DispatchQueue.main.async { for paneID in paused { self.callbacks.onPanePaused(paneID) } }
            }
            let continued = pauseScanner.continued
            let kittyEvents = kittyUploadScanner.scan(data)
            if !kittyEvents.isEmpty {
                keepKittyUploads(kittyEvents)
                callbacks.onKittyUploads(kittyEvents)
            }
            pendingWindowRelists += windowCloseScanner.scan(data)
            if sessionsChangedScanner.scan(data) > 0 {
                DispatchQueue.main.async { self.callbacks.onSessionsChanged() }
            }
            lineFraming.scan(data)
            isFeeding = true
            var result = data.withUnsafeBytes { bytes in
                ghostty_tmux_client_feed(
                    client,
                    bytes.bindMemory(to: UInt8.self).baseAddress,
                    bytes.count
                )
            }
            isFeeding = false
            publishPendingTopology()
            if !continued.isEmpty {
                // After the feed: the recapture's replies, applied with the continue's, are in the terminals.
                DispatchQueue.main.async { for paneID in continued { self.callbacks.onPaneContinued(paneID) } }
            }
            if result == GHOSTTY_TMUX_RESULT_OK { result = feedPendingKittyRestores(to: client) }
            if result == GHOSTTY_TMUX_RESULT_OK { result = feedPendingWindowRelists(to: client) }
            if state == .attaching {
                publishState(.syncing)
            }
            let outboundBytes = drainOutbound()
            GhosttyRuntimeTrace.perf(
                "tmuxFeed bytes=\(data.count) wait_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: enqueuedAt, to: applyStart)) apply_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: applyStart)) outbound_bytes=\(outboundBytes) result=\(result)"
            )
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                handleClientFailure(result)
                return
            }
        }
    }

    /// Logs what the passthrough filter took out of each pane, at most every few seconds a pane: another program's
    /// sequences landing in a picture's upload. Counts only.
    private func logPassthroughCuts() {
        let now = ContinuousClock.now
        for (pane, taken) in passthroughFilter.takeCuts() {
            var entry = passthroughCutsToLog[pane] ?? (TmuxPassthroughFilter.Cuts(), nil)
            entry.cuts.sequences += taken.sequences
            entry.cuts.bytes += taken.bytes
            passthroughCutsToLog[pane] = entry
        }
        for (pane, entry) in passthroughCutsToLog where entry.cuts.sequences > 0 {
            if let since = entry.since, now - since < .seconds(5) { continue }
            VoiceMuxLog.info(.tmux, "passthrough.foreignCut", [
                "pane": pane.rawValue, "sequences": entry.cuts.sequences, "bytes": entry.cuts.bytes,
            ])
            passthroughCutsToLog[pane] = (TmuxPassthroughFilter.Cuts(), now)
        }
    }

    // MARK: Kept kitty uploads

    /// Keeps the uploads the panes' output finished on the phone, and forgets the ones their programs deleted.
    private func keepKittyUploads(_ events: [TmuxKittyUploadScanner.Event]) {
        preconditionOnWriterQueue()
        guard let kittyImageKeeping, let kittyCacheScope else { return }
        let cache = kittyImageKeeping.cache
        for event in events {
            switch event {
            case .upload(let pane, let imageID, let passthroughs):
                cache.store(passthroughs, imageID: imageID, pane: pane, scope: kittyCacheScope)
            case .deleted(let pane, let imageID):
                cache.drop(imageID: imageID, pane: pane, scope: kittyCacheScope)
            case .deletedAll(let pane):
                cache.dropPane(pane, scope: kittyCacheScope)
            }
        }
    }

    /// Puts back, from the phone's own copy, the kitty pictures `pane` shows placeholders for but has no upload of
    /// (a relaunch, or a reconnect with nothing to carry): each is fed as tmux's own `%output` lines for the pane, at
    /// a line's start outside a reply. Calls back on main with the ids it has no copy of.
    func restoreKittyImages(
        _ imageIDs: Set<UInt32>,
        pane: TmuxPaneID,
        completion: @escaping @MainActor @Sendable (Set<UInt32>) -> Void
    ) {
        queue.async { [self] in
            func finish(_ unrestored: Set<UInt32>) {
                DispatchQueue.main.async { MainActor.assumeIsolated { completion(unrestored) } }
            }
            guard client != nil, !shuttingDown else { return finish(imageIDs) }
            guard let kittyImageKeeping, let kittyCacheScope else {
                VoiceMuxLog.info(.terminal, "kittyImages.restoreSkipped", [
                    "reason": kittyImageKeeping == nil ? "not_kept" : "server_unknown",
                    "images": imageIDs.count, "pane": pane.rawValue,
                ])
                return finish(imageIDs)
            }
            var uploads: [KittySavedUpload] = []
            var unrestored: Set<UInt32> = []
            for imageID in imageIDs.sorted() {
                if let upload = kittyImageKeeping.cache.savedUpload(imageID: imageID, pane: pane, scope: kittyCacheScope) {
                    uploads.append(upload)
                } else {
                    unrestored.insert(imageID)
                }
            }
            guard !uploads.isEmpty else {
                VoiceMuxLog.info(.terminal, "kittyImages.restoreSkipped", [
                    "reason": "not_saved", "images": imageIDs.count, "pane": pane.rawValue,
                ])
                return finish(unrestored)
            }
            guard let client else { return finish(imageIDs) }
            // Heard once fed: a restore still waiting when the client fails or shuts down brings nothing back.
            pendingKittyRestores.append(PendingKittyRestore(pane: pane, uploads: uploads, unrestored: unrestored, finish: finish))
            let result = feedPendingKittyRestores(to: client)
            guard result == GHOSTTY_TMUX_RESULT_OK else { return handleClientFailure(result) }
            drainOutbound()
        }
    }

    /// Reports every restore still waiting as not brought back.
    private func failPendingKittyRestores() {
        preconditionOnWriterQueue()
        let restores = pendingKittyRestores
        pendingKittyRestores.removeAll()
        restores.forEach { $0.fail() }
    }

    /// Feeds the kept uploads waiting for a line's start outside a reply, if the stream is at one. A pane whose own
    /// upload is still arriving keeps its restores until that upload is through: fed in between its chunks, either
    /// picture would be lost.
    private func feedPendingKittyRestores(to client: ghostty_tmux_client_t) -> ghostty_tmux_result_e {
        preconditionOnWriterQueue()
        guard !pendingKittyRestores.isEmpty, lineFraming.acceptsLine else { return GHOSTTY_TMUX_RESULT_OK }
        var restores = pendingKittyRestores[...]
        pendingKittyRestores.removeAll()
        while let restore = restores.popFirst() {
            let pane = restore.pane, uploads = restore.uploads
            guard !kittyUploadScanner.isMidUpload(pane) else {
                pendingKittyRestores.append(restore)
                continue
            }
            var lines = Data()
            let header = Data("%output %\(pane.rawValue) ".utf8)
            for upload in uploads {
                for payload in upload.payloads {
                    lines.append(header)
                    lines.append(payload)
                    lines.append(UInt8(ascii: "\n"))
                }
            }
            let result = lines.withUnsafeBytes { bytes in
                ghostty_tmux_client_feed(client, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                VoiceMuxLog.warning(.terminal, "kittyImages.restoreFailed", [
                    "result": result.rawValue, "images": uploads.count, "pane": pane.rawValue,
                ])
                restore.fail()
                pendingKittyRestores.append(contentsOf: restores)
                return result
            }
            VoiceMuxLog.info(.terminal, "kittyImages.restoredFromDisk", [
                "images": uploads.count, "bytes": uploads.reduce(0) { $0 + $1.bytes }, "pane": pane.rawValue,
            ])
            restore.finish(restore.unrestored)
        }
        return GHOSTTY_TMUX_RESULT_OK
    }

    /// Has the client list the windows again after tmux closed one: GhosttyKit's client leaves `%window-close`
    /// alone, and lists the windows on `%window-add`. The list drops a closed window and keeps one tmux still links
    /// here. The line goes in after tmux's own, at a line's start outside a reply; one list covers every close
    /// waiting for it.
    private func feedPendingWindowRelists(to client: ghostty_tmux_client_t) -> ghostty_tmux_result_e {
        preconditionOnWriterQueue()
        guard let last = pendingWindowRelists.last, lineFraming.acceptsLine else { return GHOSTTY_TMUX_RESULT_OK }
        for window in pendingWindowRelists {
            VoiceMuxLog.debug(.tmux, "window.closeRelisted", ["window": window.rawValue])
        }
        pendingWindowRelists.removeAll()
        let line = Data("%window-add @\(last.rawValue)\n".utf8)
        return line.withUnsafeBytes { bytes in
            ghostty_tmux_client_feed(client, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
    }

    @discardableResult
    private func drainOutbound() -> Int {
        preconditionOnWriterQueue()
        guard let client, let outboundSink else { return 0 }
        var bytes = ghostty_tmux_bytes_s()
        let result = ghostty_tmux_client_outbound(client, &bytes)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(result)
            return 0
        }
        guard bytes.len > 0 else { return 0 }
        guard let pointer = bytes.ptr else {
            handleClientFailure(GHOSTTY_TMUX_RESULT_CLIENT_FAILED)
            return 0
        }

        let owned = Data(bytes: pointer, count: bytes.len)
        let consumeResult = ghostty_tmux_client_consume(client, bytes.len)
        guard consumeResult == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(consumeResult)
            return 0
        }
        outboundSink(owned)
        return owned.count
    }

    // MARK: Native actions

    /// Handles one action from GhosttyKit's tmux client; internal for tests.
    func handleAction(_ action: ghostty_tmux_action_s) {
        preconditionOnWriterQueue()
        // Anything else main hears of comes after the topology tmux sent before it, as it did.
        if action.tag != GHOSTTY_TMUX_ACTION_TOPOLOGY { publishPendingTopology() }
        switch action.tag {
        case GHOSTTY_TMUX_ACTION_EXIT:
            failOutstandingPaneDirectoryQueries(with: .sessionUnavailable)
            failOutstandingCommandReplies()
            failOutstandingTrackedInput()
            deferredNavigationIntent = nil
            successfulMutationRequiredAfterRevision = nil
            viewportClaimAwaitingTopology = false
            endRenderHoldTracking()
            let exit = action.value.exit
            let detail = decodeTmuxString(exit.detail)
            VoiceMuxLog.info(.tmux, "exit", ["reason": exit.reason.rawValue, "detail": detail])
            switch exit.reason {
            case GHOSTTY_TMUX_EXIT_UNSUPPORTED_VERSION:
                publishState(.closed(.unsupportedVersion(detail)))
            case GHOSTTY_TMUX_EXIT_SERVER:
                publishState(.detached(.serverExited(detail.isEmpty ? nil : detail)))
            default:
                publishState(.detached(.channelAborted))
            }

        case GHOSTTY_TMUX_ACTION_TOPOLOGY:
            handleTopology(action.value.topology)

        case GHOSTTY_TMUX_ACTION_PANE_CHANGED:
            handlePaneChanged(action.value.pane_change)

        case GHOSTTY_TMUX_ACTION_COMMAND_COMPLETE:
            handleCommandCompletion(action.value.command)

        case GHOSTTY_TMUX_ACTION_INPUT_FAILED:
            _ = decodeTmuxString(action.value.input_failure)
            DispatchQueue.main.async { self.callbacks.onRequestFailed(.sendInput) }

        case GHOSTTY_TMUX_ACTION_HISTORY_TRUNCATED:
            // The pane's history capture was too large to keep; it's captured again with fewer rows, and the
            // rows above them are lost, so a reconnect's anchor up there can't be found.
            let truncation = action.value.history_truncation
            VoiceMuxLog.warning(.terminal, "history.dropped", [
                "reason": "reply_too_large", "pane": truncation.pane_id,
                "requested_rows": truncation.requested_rows, "kept_rows": truncation.kept_rows,
                "bytes": truncation.dropped_bytes,
            ])

        case GHOSTTY_TMUX_ACTION_SUBSCRIPTION_CHANGED:
            // The bytes are borrowed for this callback only.
            let change = action.value.subscription_change
            let name = decodeTmuxString(change.name)
            let value = decodeTmuxString(change.value)
            DispatchQueue.main.async { self.callbacks.onSubscriptionChanged(name, value) }

        default:
            // A GhosttyKit newer than this app reports something it doesn't know yet. The session goes on, so
            // the app and the framework needn't move in lockstep.
            VoiceMuxLog.warning(.tmux, "action.unknown", ["tag": action.tag.rawValue])
        }
    }

    private func handleTopology(_ action: ghostty_tmux_topology_action_s) {
        preconditionOnWriterQueue()
        var accumulator = TopologyAccumulator()
        let visitResult = withUnsafeMutablePointer(to: &accumulator) { accumulator in
            ghostty_tmux_topology_visit(
                action.view,
                UnsafeMutableRawPointer(accumulator),
                { userdata, record in
                    guard let userdata, let record else { return }
                    userdata.assumingMemoryBound(to: TopologyAccumulator.self)
                        .pointee.append(record.pointee)
                }
            )
        }
        guard visitResult == GHOSTTY_TMUX_RESULT_OK else {
            handleClientFailure(visitResult)
            return
        }

        let reportedSessionName = decodeTmuxString(action.session_name)
        let reportedWindowIDs = Set(accumulator.windows.map(\.id))
        if let rename = sessionRename {
            if rename.from == reportedSessionName, !rename.windowIDs.isDisjoint(with: reportedWindowIDs) {
                sessionRename?.windowIDs = reportedWindowIDs
            } else {
                sessionRename = nil
            }
        }
        let snapshot = TopologySnapshot(
            sessionName: sessionRename?.to ?? reportedSessionName,
            windows: accumulator.windows,
            panes: accumulator.panes,
            activeWindowID: accumulator.windows.first(where: \.active)?.id
        )
        let previousPaneIDs = Set(topology?.panes.map(\.id) ?? [])
        let previousActivePaneID = activePaneID(in: topology)
        let nextPaneIDs = Set(snapshot.panes.map(\.id))
        let removed = previousPaneIDs.subtracting(nextPaneIDs).sorted()
        topology = snapshot
        topologyRevision &+= 1
        clearScanner.setPaneRows(Dictionary(snapshot.panes.map { ($0.id, Int($0.height)) }, uniquingKeysWith: { $1 }))
        clearSatisfiedMutationBarrier()
        clearSatisfiedViewportClaim()

        if previousActivePaneID != nil, let active = activePaneID(in: snapshot), active != previousActivePaneID {
            logPassthroughs(of: active, at: "switch")
        }
        for paneID in removed {
            loggedPassthroughBreaks.removeValue(forKey: paneID)
            retainedPaneIDs.remove(paneID)
            surfacesByPaneID.removeValue(forKey: paneID)
            renderHolds.removeValue(forKey: paneID)
            renderHoldGenerations.removeValue(forKey: paneID)
            kittyUploadScanner.forget(paneID)
            passthroughFilter.forget(paneID)
            passthroughCutsToLog.removeValue(forKey: paneID)
            clearScanner.forget(paneID)
            if let kittyImageKeeping, let kittyCacheScope { kittyImageKeeping.cache.dropPane(paneID, scope: kittyCacheScope) }
        }
        let didBecomeReady = state != .ready
        VoiceMuxLog.info(.tmux, "topology", [
            "windows": snapshot.windows.count, "panes": snapshot.panes.count, "removed": removed.count,
            "revision": topologyRevision, "first": didBecomeReady,
        ])
        if didBecomeReady { VoiceMuxLog.info(.tmux, "state", ["state": "ready"]) }
        state = .ready
        let published = PendingTopology(
            snapshot: snapshot,
            removed: (pendingTopology?.removed ?? []) + removed,
            becameReady: pendingTopology?.becameReady == true || didBecomeReady
        )
        pendingTopology = published
        if !isFeeding { publishPendingTopology() }
        admitDeferredMutationsIfPossible()
        applyZoomDecisions(to: snapshot)
    }

    private struct PendingTopology {
        let snapshot: TopologySnapshot
        let removed: [TmuxPaneID]
        let becameReady: Bool
    }

    /// Main hears of the last topology tmux reported, with every pane the topologies since the last one it heard
    /// of removed.
    private func publishPendingTopology() {
        preconditionOnWriterQueue()
        guard let pending = pendingTopology else { return }
        pendingTopology = nil
        DispatchQueue.main.async {
            if pending.becameReady { self.callbacks.onState(.ready) }
            for paneID in pending.removed { self.callbacks.onPaneRemoved(paneID) }
            self.callbacks.onTopology(pending.snapshot)
        }
    }

    /// Runs inside the client's topology callback, which it makes before
    /// queueing its own commands that load the topology's new panes: every
    /// zoom submitted here reaches tmux first, so each pane is loaded once, at
    /// the size it is shown at. The enclosing pump drains them.
    private func applyZoomDecisions(to topology: TopologySnapshot) {
        preconditionOnWriterQueue()
        ownedZoomWindowIDs.formIntersection(topology.windows.map(\.id))
        applyZoomDefault(afterSettingChange: false)
        if !didQueryZoomMarks {
            didQueryZoomMarks = true
            admitZoomMarksQuery()
        }
        // A zoom of VoiceMux's that the topology shows gone is forgotten only if
        // tmux, when the forget runs, also finds it gone.
        for window in topology.windows
        where !window.zoomed
            && ownedZoomWindowIDs.contains(window.id)
            && zoomsInFlight[window.id] == nil {
            guard let group = zoomCommands.forgetAndReadback(windowID: window.id) else { continue }
            _ = admitZoomGroup(group, request: nil) { _ in nil }
        }
    }

    private func handlePaneChanged(_ change: ghostty_tmux_pane_change_s) {
        preconditionOnWriterQueue()
        guard let client else { return }
        let paneID = TmuxPaneID(change.pane_id)
        let holdEnded = trackRenderHold(of: paneID, held: change.render_hold, generation: change.render_hold_generation)
        let endedAt = ContinuousClock.now
        logPassthroughBreak(of: paneID, client: client)

        if retainedPaneIDs.insert(paneID).inserted {
            var terminal: ghostty_terminal_t?
            let result = ghostty_tmux_client_retain_pane_terminal(
                client,
                paneID.rawValue,
                &terminal
            )
            guard result == GHOSTTY_TMUX_RESULT_OK, let terminal else {
                retainedPaneIDs.remove(paneID)
                DispatchQueue.main.async { self.callbacks.onPaneSurfaceFailed(paneID, nil) }
                return
            }
            logPassthroughs(of: paneID, at: "hydrated")
            let handoff = RetainedPaneTerminal(paneID: paneID, handle: terminal)
            DispatchQueue.main.async { self.callbacks.onPaneTerminal(handoff) }
            return
        }

        paneTerminalChanged(paneID)
        // After the change, so main counts the output before it hears the update ended.
        if holdEnded { DispatchQueue.main.async { self.callbacks.onPaneRenderHoldEnded(paneID, endedAt) } }
    }

    private func passthroughStats(
        of paneID: TmuxPaneID,
        client: ghostty_tmux_client_t
    ) -> ghostty_tmux_pane_passthrough_stats_s? {
        var stats = ghostty_tmux_pane_passthrough_stats_s()
        guard ghostty_tmux_client_pane_passthrough_stats(client, paneID.rawValue, &stats) == GHOSTTY_TMUX_RESULT_OK
        else { return nil }
        return stats
    }

    /// The pane's passthrough counts (a kitty image upload is one), at debug, when it hydrates or is switched to.
    private func logPassthroughs(of paneID: TmuxPaneID, at moment: String) {
        preconditionOnWriterQueue()
        guard let client, let stats = passthroughStats(of: paneID, client: client) else { return }
        VoiceMuxLog.debug(.tmux, "passthrough", [
            "pane": paneID.rawValue, "at": moment, "begins": stats.begins, "ends": stats.ends,
            "breaks": stats.foreign_escapes, "recaptures_inside": stats.recaptures_inside,
        ])
    }

    /// A passthrough broken by another escape sequence can show its data, such as an image's base64, as text.
    /// Each new break logs a warning with the bytes around the first one, their text masked (see
    /// `passthroughBreakShape`).
    private func logPassthroughBreak(of paneID: TmuxPaneID, client: ghostty_tmux_client_t) {
        guard let stats = passthroughStats(of: paneID, client: client),
              stats.foreign_escapes > loggedPassthroughBreaks[paneID, default: 0]
        else { return }
        loggedPassthroughBreaks[paneID] = stats.foreign_escapes
        let first = withUnsafeBytes(of: stats.first_break) { Array($0.prefix(Int(stats.first_break_len))) }
        VoiceMuxLog.warning(.tmux, "passthrough.broken", [
            "pane": paneID.rawValue, "breaks": stats.foreign_escapes, "begins": stats.begins, "ends": stats.ends,
            "first": Self.passthroughBreakShape(first),
        ])
    }

    /// The bytes around a passthrough's break with their content masked: escapes and control bytes are written out
    /// and the two bytes after each escape (which name the sequence) kept, but other text becomes `*`, so terminal
    /// content can't reach the log.
    static func passthroughBreakShape(_ bytes: [UInt8]) -> String {
        var shape = ""
        var keep = 0
        for byte in bytes {
            if byte == 0x1b {
                shape += "\\e"
                keep = 2
            } else if byte < 0x20 || byte == 0x7f {
                shape += "\\x" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
                keep = 0
            } else if keep > 0, byte < 0x80 {
                shape.unicodeScalars.append(UnicodeScalar(byte))
                keep -= 1
            } else {
                shape += "*"
                keep = 0
            }
        }
        return shape
    }

    private func paneTerminalChanged(_ paneID: TmuxPaneID) {
        guard redrawPane(paneID) else { return }

        if activePaneID(in: topology) == paneID {
            paneChangeCoalescer.paneChanged(paneID)
        }
    }

    /// Wakes the pane's renderer. False when its surface failed and was dropped.
    @discardableResult
    private func redrawPane(_ paneID: TmuxPaneID) -> Bool {
        guard let surface = surfacesByPaneID[paneID] else { return true }
        let result = ghostty_terminal_surface_terminal_changed(surface.value)
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
            surfacesByPaneID.removeValue(forKey: paneID)
            DispatchQueue.main.async { self.callbacks.onPaneSurfaceFailed(paneID, surface) }
            return false
        }
        return true
    }

    // MARK: Typing prediction

    /// Turns GhosttyKit's local echo prediction on or off. Off, no guesses are drawn.
    func setPredictsTyping(_ enabled: Bool) {
        queue.async { [self] in
            guard predictsTyping != enabled else { return }
            predictsTyping = enabled
            guard let client, !shuttingDown else { return }
            _ = ghostty_tmux_client_set_prediction(client, enabled)
            if !enabled {
                for paneID in stopPredictionExpiry() { redrawPane(paneID) }
            }
        }
    }

    private func applyPrediction(to client: ghostty_tmux_client_t) {
        roundTripStarts.removeAll()
        _ = ghostty_tmux_client_set_prediction(client, predictsTyping)
        pushedRttMilliseconds = nil
        if let rtt = rttEstimator.medianMilliseconds,
           ghostty_tmux_client_set_rtt(client, rtt) == GHOSTTY_TMUX_RESULT_OK {
            pushedRttMilliseconds = rtt
        }
    }

    private func recordRoundTrip(startedAt start: ContinuousClock.Instant) {
        rttEstimator.record(roundTripClock.now - start)
        guard let client, let rtt = rttEstimator.medianMilliseconds, rtt != pushedRttMilliseconds else { return }
        if ghostty_tmux_client_set_rtt(client, rtt) == GHOSTTY_TMUX_RESULT_OK {
            pushedRttMilliseconds = rtt
        }
    }

    /// A key was queued for `paneID`: GhosttyKit may have guessed its echo, so the pane is redrawn and the guesses
    /// expire on a timer, which drops them even when no output comes.
    private func keySent(to paneID: TmuxPaneID) {
        let predicting = predictsTyping
            && (pushedRttMilliseconds ?? 0) >= TmuxPredictionExpiry.minimumRttMilliseconds
        guard predicting else { return }
        redrawPane(paneID)
        if predictionExpiry.keySent(to: paneID, predicting: true) { startPredictionExpiryTimer() }
    }

    private func startPredictionExpiryTimer() {
        guard predictionExpiryTimer == nil else { return }
        let interval = DispatchTimeInterval.milliseconds(
            Int(TmuxPredictionExpiry.interval / .milliseconds(1))
        )
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.expirePredictions() }
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        timer.activate()
        predictionExpiryTimer = timer
    }

    private func expirePredictions() {
        preconditionOnWriterQueue()
        guard let client, !shuttingDown else {
            _ = stopPredictionExpiry()
            return
        }
        var changed = false
        var pending = false
        guard ghostty_tmux_client_expire_predictions(client, &changed, &pending) == GHOSTTY_TMUX_RESULT_OK else {
            _ = stopPredictionExpiry()
            return
        }
        for paneID in predictionExpiry.ticked(changed: changed, pending: pending) { redrawPane(paneID) }
        if !predictionExpiry.isRunning {
            predictionExpiryTimer?.cancel()
            predictionExpiryTimer = nil
        }
    }

    /// Stops the expiry timer and returns the panes that may still draw guesses.
    private func stopPredictionExpiry() -> Set<TmuxPaneID> {
        predictionExpiryTimer?.cancel()
        predictionExpiryTimer = nil
        return predictionExpiry.stop()
    }

    // MARK: Render holds

    /// A hold times out a fixed time after it begins; a hold seen to end needs nothing. True when the output ended a
    /// hold since the last report: one being timed that is no longer held or was followed by another, or one that
    /// began and ended between the two reports. A hold the timeout ended isn't timed any more, so the reset its
    /// program sends later ends nothing.
    private func trackRenderHold(of paneID: TmuxPaneID, held: Bool, generation: UInt64) -> Bool {
        let last = renderHoldGenerations.updateValue(generation, forKey: paneID) ?? 0
        let began = generation &- last
        let ended = renderHolds[paneID] != nil ? (!held || began > 0) : (began > 0 && (!held || began > 1))
        guard held else {
            renderHolds.removeValue(forKey: paneID)
            return ended
        }
        guard renderHolds[paneID]?.generation != generation else { return ended }
        renderHolds[paneID] = RenderHold(generation: generation, began: .now, deadline: .now() + renderHoldTimeout)
        if renderHoldTimer == nil { scheduleRenderHoldTimer() }
        return ended
    }

    /// One timer for the earliest deadline. A hold that begins again only moves its own deadline, so a program that
    /// draws every frame inside a hold wakes this at most once per timeout.
    private func scheduleRenderHoldTimer() {
        guard let earliest = renderHolds.values.map(\.deadline).min() else {
            renderHoldTimer?.cancel()
            renderHoldTimer = nil
            return
        }
        let timer = renderHoldTimer ?? {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.endExpiredRenderHolds() }
            timer.activate()
            renderHoldTimer = timer
            return timer
        }()
        timer.schedule(deadline: earliest, leeway: .milliseconds(50))
    }

    private func endExpiredRenderHolds() {
        preconditionOnWriterQueue()
        guard let client, !shuttingDown else { return }
        let now = DispatchTime.now()
        let expired = renderHolds.filter { $0.value.deadline <= now }.map(\.key)
        for paneID in expired {
            guard let blockBegan = renderHolds.removeValue(forKey: paneID)?.began else { continue }
            let endedAt = ContinuousClock.now
            guard ghostty_tmux_client_end_render_hold(client, paneID.rawValue) == GHOSTTY_TMUX_RESULT_OK else {
                continue
            }
            // Main hears of it before the renderer is woken, so it takes the pane's frame before the half-drawn update.
            DispatchQueue.main.async { self.callbacks.onPaneRenderHoldTimedOut(paneID, endedAt, blockBegan) }
            paneTerminalChanged(paneID)
        }
        scheduleRenderHoldTimer()
    }

    private func endRenderHoldTracking() {
        renderHolds.removeAll()
        renderHoldGenerations.removeAll()
        renderHoldTimer?.cancel()
        renderHoldTimer = nil
    }

    private func handleCommandCompletion(_ completion: ghostty_tmux_command_completion_s) {
        preconditionOnWriterQueue()
        if let windowID = zoomsInFlight.first(where: { $0.value.lastToken == completion.token })?.key {
            zoomsInFlight.removeValue(forKey: windowID)
        }
        if let start = roundTripStarts.removeValue(forKey: completion.token),
           completion.status == GHOSTTY_TMUX_COMMAND_SUCCESS {
            recordRoundTrip(startedAt: start)
        }
        guard let outstanding = requestsByToken.removeValue(forKey: completion.token) else { return }
        switch outstanding {
        case .viewportClaim:
            viewportClaimAwaitingTopology = completion.status == GHOSTTY_TMUX_COMMAND_SUCCESS
                && !activeViewportMatchesClientSize
            return
        case .trackedInput(let completionHandler):
            let succeeded = completion.status == GHOSTTY_TMUX_COMMAND_SUCCESS
            if !succeeded {
                reportRequestFailure(.sendInput)
            }
            completionHandler(succeeded)
            return
        case .paneCurrentDirectory(let query, let completionHandler):
            completionHandler(paneQueryResult(query, for: completion))
            return
        case .commandReply(let completionHandler):
            completionHandler(commandReplyResult(for: completion))
            return
        case .zoomMarks:
            adoptZoomMarks(from: completion)
            return
        case .zoomReadback(let windowID):
            guard completion.status == GHOSTTY_TMUX_COMMAND_SUCCESS,
                  let mark = zoomOwner?.marks(fromQueryReply: decodeTmuxString(completion.body))
                      .first(where: { $0.windowID == windowID })
            else { return }
            if mark.isOwn, mark.zoomed {
                ownedZoomWindowIDs.insert(windowID)
            } else {
                ownedZoomWindowIDs.remove(windowID)
            }
            return
        case .unsettledAction(let request):
            if completion.status != GHOSTTY_TMUX_COMMAND_SUCCESS,
               completion.status != GHOSTTY_TMUX_COMMAND_SKIPPED {
                reportRequestFailure(request)
            }
            return
        case .action(let request, let topologyRevisionAtSubmission):
            handleActionCompletion(
                completion,
                request: request,
                topologyRevisionAtSubmission: topologyRevisionAtSubmission
            )
        }
    }

    private func handleActionCompletion(
        _ completion: ghostty_tmux_command_completion_s,
        request: Request,
        topologyRevisionAtSubmission: UInt64
    ) {
        preconditionOnWriterQueue()
        switch completion.status {
        case GHOSTTY_TMUX_COMMAND_SUCCESS:
            if requestMutatesTopology(request) {
                successfulMutationRequiredAfterRevision = max(
                    successfulMutationRequiredAfterRevision ?? 0,
                    topologyRevisionAtSubmission
                )
            }
        case GHOSTTY_TMUX_COMMAND_SKIPPED:
            break
        case GHOSTTY_TMUX_COMMAND_ERROR_BLOCK:
            _ = decodeTmuxString(completion.body)
            DispatchQueue.main.async { self.callbacks.onRequestFailed(request) }
        default:
            DispatchQueue.main.async { self.callbacks.onRequestFailed(request) }
        }
        clearSatisfiedMutationBarrier()
        admitDeferredMutationsIfPossible()
    }

    /// The attach's reading of every window's zoom and mark, newer than every
    /// readback before it: the zooms still marked as this owner's are VoiceMux's,
    /// and marks whose zoom is gone are forgotten. Bookkeeping only, so a
    /// failed query or forget reports nothing.
    private func adoptZoomMarks(from completion: ghostty_tmux_command_completion_s) {
        guard completion.status == GHOSTTY_TMUX_COMMAND_SUCCESS,
              let zoomOwner,
              let client,
              outboundSink != nil,
              !shuttingDown
        else { return }
        let allMarks = zoomOwner.marks(fromQueryReply: decodeTmuxString(completion.body))
        adoptZoomChoices(allMarks)
        let marks = allMarks.filter(\.isOwn)
        ownedZoomWindowIDs = Set(marks.filter(\.zoomed).map(\.windowID))
        for mark in marks where !mark.zoomed {
            let (result, _) = enqueueCommandTokenOnWriter(
                zoomOwner.forgetCommand(windowID: mark.windowID),
                client: client
            )
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                failClientIfUnusable(result)
                return
            }
        }
    }

    /// The windows the user chose a zoom for with a pinch, on any device: the
    /// default leaves them alone, and a default line sent before the marks
    /// reply that undid the choice is undone in turn.
    private func adoptZoomChoices(_ marks: [TmuxZoomMark]) {
        let defaultZooms = defaultZoomsBeforeChoices ?? [:]
        defaultZoomsBeforeChoices = nil
        for mark in marks {
            guard let zoomedIn = mark.choice else { continue }
            zoomDefault?.recordWindowChoice(mark.windowID)
            guard let endsZoomed = defaultZooms[mark.windowID], endsZoomed != zoomedIn else { continue }
            let group: TmuxZoomCommands.Group
            if zoomedIn {
                guard let paneID = topology?.windows.first(where: { $0.id == mark.windowID })?.activePaneID
                else { continue }
                group = zoomCommands.userZoomed(windowID: mark.windowID, paneID: paneID)
            } else {
                group = zoomCommands.userUnzoomed(windowID: mark.windowID)
            }
            _ = admitZoomGroup(group, request: .zoomPane) { _ in .unsettledAction(.zoomPane) }
        }
    }

    private func admitZoomMarksQuery() {
        preconditionOnWriterQueue()
        guard zoomOwner != nil, let client, outboundSink != nil, !shuttingDown else { return }
        let (result, token) = enqueueCommandTokenOnWriter(TmuxZoomOwner.marksQuery, client: client)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            failClientIfUnusable(result)
            return
        }
        requestsByToken[token] = .zoomMarks
    }

    // MARK: Renderer registration and lifetime fence

    func registerTerminalSurface(
        paneID: TmuxPaneID,
        surface: ghostty_terminal_surface_t,
        completion: @escaping @MainActor @Sendable (Result<Void, SurfaceRegistrationError>) -> Void
    ) {
        let handle = TerminalSurfaceHandle(value: surface)
        queue.async { [self, handle] in
            let result: Result<Void, SurfaceRegistrationError>
            if client == nil || shuttingDown {
                result = .failure(.clientUnavailable)
            } else if !retainedPaneIDs.contains(paneID) {
                result = .failure(.paneUnknown)
            } else if surfacesByPaneID[paneID] != nil {
                result = .failure(.alreadyRegistered)
            } else {
                surfacesByPaneID[paneID] = handle
                result = .success(())
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }

    /// Completion is the happens-before fence: every earlier terminal-change
    /// notification has returned and no later one can dereference the handle.
    func unregisterTerminalSurface(
        paneID: TmuxPaneID,
        surface: ghostty_terminal_surface_t,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let handle = TerminalSurfaceHandle(value: surface)
        queue.async { [self, handle] in
            if surfacesByPaneID[paneID] == handle {
                surfacesByPaneID.removeValue(forKey: paneID)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion() }
            }
        }
    }

    // MARK: Input and commands

    func sendInput(paneID: TmuxPaneID, _ bytes: Data) -> Bool {
        guard !bytes.isEmpty else { return true }
        noteEnter(in: bytes, paneID: paneID)
        queue.async { [self, bytes] in
            guard let client, outboundSink != nil, !shuttingDown else {
                DispatchQueue.main.async { self.callbacks.onRequestFailed(.sendInput) }
                return
            }
            // One send-keys at a time is timed for the round trip; tmux answering it reports a failure as an
            // untracked send's error would.
            if roundTripStarts.isEmpty {
                admitTrackedInputOnWriter(completion: { _ in }, timedFor: paneID) { client, token in
                    bytes.withUnsafeBytes { buffer in
                        ghostty_tmux_client_send_pane_input_tracked(
                            client,
                            paneID.rawValue,
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            buffer.count,
                            token
                        )
                    }
                }
                return
            }
            _ = admitActiveViewportClaimIfNeeded()
            let result = bytes.withUnsafeBytes { buffer in
                ghostty_tmux_client_send_pane_input(
                    client,
                    paneID.rawValue,
                    buffer.bindMemory(to: UInt8.self).baseAddress,
                    buffer.count
                )
            }
            if result == GHOSTTY_TMUX_RESULT_OK {
                keySent(to: paneID)
                _ = drainOutbound()
            } else {
                reportImmediateFailure(result, request: .sendInput)
            }
        }
        return true
    }

    /// Tells the session that Enter went to `paneID`, so its shell history is read again. Never the bytes.
    private func noteEnter(in bytes: Data, paneID: TmuxPaneID) {
        guard bytes.contains(0x0D) else { return }
        let callbacks = callbacks
        DispatchQueue.main.async { callbacks.onEnterSent(paneID) }
    }

    /// Sends one terminal payload and completes only when tmux answers for
    /// that exact send-keys command (or the session can no longer do so).
    func sendTrackedInput(
        paneID: TmuxPaneID,
        _ bytes: Data,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        guard !bytes.isEmpty else { return false }
        noteEnter(in: bytes, paneID: paneID)
        queue.async { [self, bytes] in
            admitTrackedInputOnWriter(completion: completion, timedFor: paneID) { client, token in
                bytes.withUnsafeBytes { buffer in
                    ghostty_tmux_client_send_pane_input_tracked(
                        client,
                        paneID.rawValue,
                        buffer.bindMemory(to: UInt8.self).baseAddress,
                        buffer.count,
                        token
                    )
                }
            }
        }
        return true
    }

    /// Pastes text into a pane the way tmux pastes a buffer: tmux, which
    /// knows the pane's modes, wraps it in a bracketed paste when the pane's
    /// program asked for one. Completes once tmux has written the text to
    /// the pane (or the session can no longer do so).
    func sendPaste(
        paneID: TmuxPaneID,
        _ text: String,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        guard !text.isEmpty else { return false }
        queue.async { [self] in
            admitTrackedInputOnWriter(completion: completion) { client, token in
                var text = text
                return text.withUTF8 { buffer in
                    ghostty_tmux_client_paste_pane(
                        client,
                        paneID.rawValue,
                        buffer.baseAddress,
                        buffer.count,
                        token
                    )
                }
            }
        }
        return true
    }

    /// `timedFor` is the pane a send-keys goes to: its answer times the round trip, and its key may be predicted.
    private func admitTrackedInputOnWriter(
        completion: @escaping @Sendable (Bool) -> Void,
        timedFor paneID: TmuxPaneID? = nil,
        _ admit: (ghostty_tmux_client_t, UnsafeMutablePointer<UInt64>) -> ghostty_tmux_result_e
    ) {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            reportRequestFailure(.sendInput)
            completion(false)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()
        var token: UInt64 = 0
        let result = admit(client, &token)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            reportImmediateFailure(result, request: .sendInput)
            completion(false)
            return
        }
        requestsByToken[token] = .trackedInput(completion)
        if let paneID {
            roundTripStarts[token] = roundTripClock.now
            keySent(to: paneID)
        }
        _ = drainOutbound()
    }

    func setClientSize(
        cols: UInt32,
        rows: UInt32,
        claimActiveViewport: Bool = false
    ) {
        guard cols > 0, rows > 0, cols <= UInt16.max, rows <= UInt16.max else {
            DispatchQueue.main.async { self.callbacks.onRequestFailed(.setClientSize) }
            return
        }
        let nextSize = ClientSize(cols: cols, rows: rows)
        queue.async { [self] in
            guard !shuttingDown else { return }
            guard client != nil else {
                clientSize = nextSize
                return
            }
            var admittedWork = false
            if clientSize != nextSize {
                guard admitClientSizeOnWriter(nextSize) else { return }
                clientSize = nextSize
                admittedWork = true
            }
            if claimActiveViewport, admitActiveViewportClaimIfNeeded() {
                admittedWork = true
            }
            if admittedWork { _ = drainOutbound() }
        }
    }

    /// A new window, called `name` when given. False, with nothing sent, for a name that isn't a
    /// valid window name (`isValidWindowName`).
    @discardableResult
    func requestNewWindow(name: String? = nil) -> Bool {
        if let name, !Self.isValidWindowName(name) { return false }
        let command = name.map { "new-window -n \(Self.literalName($0))" } ?? "new-window"
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            enqueueOnWriter(command: command, request: .newWindow)
        }
        return true
    }

    /// A window name tmux takes as one line: not empty, no control characters.
    static func isValidWindowName(_ name: String) -> Bool {
        !name.isEmpty && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Renames `windowID`. False, with nothing sent, for a name that can't be one tmux word on one line.
    @discardableResult
    func requestRenameWindow(windowID: TmuxWindowID, name: String) -> Bool {
        guard Self.isValidWindowName(name) else { return false }
        // `--`: tmux reads flags after taking the quotes away, so a name starting with `-` would be one.
        let command = "rename-window -t @\(windowID.rawValue) -- \(Self.literalName(name))"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .renameWindow)
        }
        return true
    }

    /// Moves `paneID` beside `besidePaneID`, joining that pane's window. `-d` keeps the client on its window.
    func requestJoinPane(paneID: TmuxPaneID, besidePaneID: TmuxPaneID) {
        let command = "join-pane -d -s %\(paneID.rawValue) -t %\(besidePaneID.rawValue)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .joinPane)
        }
    }

    /// Moves `windowID` to window number `index` in this session. `-d` keeps the client on its window.
    func requestMoveWindow(windowID: TmuxWindowID, toIndex index: Int) {
        let command = "move-window -d -s @\(windowID.rawValue) -t :\(index)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .moveWindow)
        }
    }

    /// Swaps two windows' places. tmux's client stays on a window number, not a window: without `-d` it keeps its
    /// number, which then holds the other window when the shown window is one of the two, and with `-d` it takes the
    /// source's new number. So the swap goes without `-d`, which leaves a background swap off the screen, and when
    /// the shown window is in it, `select-window` puts the client back on that window.
    func requestSwapWindows(windowID: TmuxWindowID, with other: TmuxWindowID) {
        let swap = "swap-window -s @\(windowID.rawValue) -t @\(other.rawValue)"
        queue.async { [self] in
            guard let shown = topology?.activeWindowID, shown == windowID || shown == other else {
                enqueueOnWriter(command: swap, request: .swapWindow)
                return
            }
            submitCommandGroupOnWriter(
                commands: [swap, "select-window -t @\(shown.rawValue)"],
                request: .swapWindow,
                drainOutbound: true
            )
        }
    }

    func requestSelectLayout(windowID: TmuxWindowID, layout: LayoutPreset) {
        let command = "select-layout -t @\(windowID.rawValue) \(layout.rawValue)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .selectLayout)
        }
    }

    /// Titles `paneID`. False, with nothing sent, for a name that can't be one tmux word on one line.
    @discardableResult
    func requestRenamePane(paneID: TmuxPaneID, name: String) -> Bool {
        guard Self.isValidWindowName(name) else {
            VoiceMuxLog.info(.tmux, "renamePane.refused")
            return false
        }
        let command = "select-pane -t %\(paneID.rawValue) -T \(Self.literalName(name))"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .renamePane)
        }
        return true
    }

    /// `name` as one single-quoted tmux word that names exactly `name`: tmux expands formats in a
    /// window name, so each `#` is doubled, which also keeps a `#()` job from running.
    static func literalName(_ name: String) -> String {
        let escaped = name
            .replacingOccurrences(of: "#", with: "##")
            .replacingOccurrences(of: "'", with: #"'\''"#)
        return "'" + escaped + "'"
    }

    /// A split of a zoomed window keeps it zoomed, on the new pane; with the
    /// multi-pane zoom default on, a split of a window's only pane zooms the
    /// new pane. tmux 3.1 has no `split-window -Z`, so the zoom follows the
    /// split in the same command line.
    func requestSplit(paneID: TmuxPaneID, direction: SplitDirection) {
        let flags = switch direction {
        case .left: "-h -b"
        case .right: "-h"
        case .up: "-v -b"
        case .down: "-v"
        }
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            let split = "split-window \(flags) -t %\(paneID.rawValue)"
            guard let window = window(containing: paneID),
                  let form = splitZoomForm(splitting: paneID, of: window)
            else {
                enqueueOnWriter(command: split, request: .splitPane)
                return
            }
            if form == .creatingZoom {
                // The split applies the default to the window it makes multi-pane.
                zoomDefault?.recordWindowChoice(window.id)
            }
            // Only the split is the user's request; once it succeeds, what
            // follows it is VoiceMux's to finish.
            guard admitZoomGroup(
                zoomCommands.split(split, windowID: window.id, form: form),
                request: .splitPane,
                completion: { index in
                    index == 0 ? .action(.splitPane, topologyRevisionAtSubmission: topologyRevision) : nil
                }
            ) else { return }
            _ = drainOutbound()
        }
    }

    private func splitZoomForm(
        splitting paneID: TmuxPaneID,
        of window: WindowInfo
    ) -> TmuxZoomCommands.SplitForm? {
        if zoomAfterSentLines(of: window) { return .keepingZoom }
        let splitsOnlyPane = topology?.panes.contains {
            $0.windowID == window.id && $0.id != paneID
        } == false
        return splitsOnlyPane && zoomDefault?.isEnabled == true ? .creatingZoom : nil
    }

    func requestClosePane(paneID: TmuxPaneID) {
        queue.async { [self] in enqueuePaneClosure(paneID) }
    }

    func requestCloseWindow(windowID: TmuxWindowID) {
        queue.async { [self] in enqueueWindowClosure(windowID) }
    }

    func requestSelectWindow(
        windowID: TmuxWindowID,
        preferredPaneID: TmuxPaneID? = nil
    ) {
        queue.async { [self] in
            submitNavigation(
                .window(windowID, preferredPaneID: preferredPaneID)
            )
        }
    }

    /// Sets `paneID`'s width or height to `cells`; tmux moves the border and reports the new layout.
    func requestResizePane(paneID: TmuxPaneID, axis: GhosttyPaneResizeAxis, cells: UInt32) {
        let flag = axis == .width ? "-x" : "-y"
        let command = "resize-pane -t %\(paneID.rawValue) \(flag) \(cells)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .resizePane)
        }
    }

    func requestSelectPane(paneID: TmuxPaneID) {
        queue.async { [self] in
            submitNavigation(.pane(paneID))
        }
    }

    /// The user's own zoom choice; the multi-pane zoom default then leaves the
    /// pane's window alone.
    func requestSetPaneZoomed(paneID: TmuxPaneID, zoomed: Bool) {
        queue.async { [self] in
            if let window = window(containing: paneID) {
                zoomDefault?.recordWindowChoice(window.id)
            }
            submitNavigation(.zoom(paneID, desired: zoomed, byUser: false))
        }
    }

    /// Expects `paneID` to be the window's active pane: tmux zooms it in.
    ///
    /// A pinch: like `requestSetPaneZoomed`, but a zoom in is the user's own,
    /// unclaimed, so no release or reconnect undoes it. A zoom out unzooms
    /// whoever zoomed the window and drops this owner's mark.
    func requestUserZoom(paneID: TmuxPaneID, zoomed: Bool) {
        queue.async { [self] in
            if let window = window(containing: paneID) {
                zoomDefault?.recordWindowChoice(window.id)
            }
            submitNavigation(.zoom(paneID, desired: zoomed, byUser: true))
        }
    }

    /// Whether each multi-pane window is zoomed (or, off, unzoomed) by
    /// default, once per window, as topologies arrive. The client applies no
    /// default until this is first called.
    func setZoomMultipaneWindowsByDefault(_ enabled: Bool) {
        queue.async { [self] in
            if zoomDefault == nil {
                zoomDefault = TmuxMultipaneZoomDefaultPolicy(isEnabled: enabled)
                applyZoomDefault(afterSettingChange: false)
            } else if zoomDefault?.setEnabled(enabled) == true {
                applyZoomDefault(afterSettingChange: true)
            }
            _ = drainOutbound()
        }
    }

    /// The session is ending: ends the multi-pane zoom default, so no later
    /// topology zooms a window, and unzooms each window whose zoom is VoiceMux's
    /// or may become so by a command line tmux runs ahead of this release.
    func requestReleaseZoom() {
        queue.async { [self] in
            zoomDefault = nil
            let claimingWindowIDs = zoomsInFlight.filter { windowID, zoom in
                zoom.mayClaim && topology?.windows.contains(where: { $0.id == windowID }) == true
            }.keys
            for windowID in ownedZoomWindowIDs.union(claimingWindowIDs).sorted(by: { $0.rawValue < $1.rawValue }) {
                _ = admitZoomGroup(
                    zoomCommands.ensureUnzoomed(windowID: windowID),
                    request: .zoomPane,
                    completion: { _ in .unsettledAction(.zoomPane) }
                )
            }
            _ = drainOutbound()
        }
    }

    func requestCopyMode(paneID: TmuxPaneID) {
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            enqueueOnWriter(
                command: "copy-mode -t %\(paneID.rawValue)",
                request: .copyMode
            )
        }
    }

    func claimActiveViewportIfNeeded() {
        queue.async { [self] in
            guard admitActiveViewportClaimIfNeeded() else { return }
            _ = drainOutbound()
        }
    }

    func requestRefreshWindowPaneMetadata(windowID: TmuxWindowID) {
        queue.async { [self] in
            preconditionOnWriterQueue()
            guard let client, outboundSink != nil, !shuttingDown else { return }
            guard topology?.windows.contains(where: { $0.id == windowID }) == true else {
                return
            }
            let result = ghostty_tmux_client_refresh_window_pane_metadata(
                client,
                windowID.rawValue
            )
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED
                    || result == GHOSTTY_TMUX_RESULT_CLOSED {
                    handleClientFailure(result)
                }
                return
            }
            _ = drainOutbound()
        }
    }

    func reclaimActiveViewport() {
        queue.async { [self] in
            guard admitActiveViewportClaim(force: true) else { return }
            _ = drainOutbound()
        }
    }

    func paneCurrentDirectory(for paneID: TmuxPaneID) async throws -> String {
        try await paneQuery(.currentDirectory, for: paneID)
    }

    /// The program in the foreground of `paneID`, as tmux's `pane_current_command` names it: a shell
    /// while the pane is at its prompt.
    func paneCurrentCommand(for paneID: TmuxPaneID) async throws -> String {
        try await paneQuery(.currentCommand, for: paneID)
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

    private func paneQuery(_ query: PaneQuery, for paneID: TmuxPaneID) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                submitPaneQueryOnWriter(
                    query,
                    paneID: paneID,
                    completion: { continuation.resume(with: $0) }
                )
            }
        }
    }

    /// Sends one tmux control-mode command and returns tmux's reply body,
    /// less one trailing newline. The command goes out byte for byte, so its
    /// quoting is the caller's. It must be one command: a line break or a `;`
    /// outside quotes would make tmux answer with more than one reply block,
    /// and the extra block would answer a later request. An empty or
    /// comment-only command parses to nothing and gets no reply block at all,
    /// so its request would take the next command's reply; it is rejected too.
    func run(_ command: String) async throws -> String {
        guard !command.contains(where: \.isNewline),
              !Self.isEmptyOrComment(command),
              !Self.containsCommandSeparator(command)
        else {
            throw TmuxCommandError.invalidCommand
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                submitCommandOnWriter(
                    command,
                    completion: { continuation.resume(with: $0) }
                )
            }
        }
    }

    /// The recent plain text of `paneID`, newest last, capped at 4096 bytes.
    /// A pane outside the current topology fails with `.paneUnavailable`
    /// before anything is written.
    func capturePane(_ paneID: TmuxPaneID, lines: Int) async throws -> TmuxPaneText {
        let command = TmuxPaneCapture.command(paneID: paneID, lines: lines)
        let body: String = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard topology?.panes.contains(where: { $0.id == paneID }) == true else {
                    continuation.resume(throwing: TmuxCommandError.paneUnavailable)
                    return
                }
                submitCommandOnWriter(command, completion: { continuation.resume(with: $0) })
            }
        }
        let (text, truncated) = TmuxPaneCapture.trimmed(body, lines: TmuxPaneCapture.clampedLines(lines))
        return TmuxPaneText(paneID: paneID, text: text, truncated: truncated)
    }

    /// Kills the session called exactly `name`. The target is `=name`, so tmux
    /// matches the name exactly rather than as a prefix or a glob (`dev` must
    /// not kill `dev-backend`). The name is single-quoted for tmux, a quote in it
    /// written `'\''`; an empty one or one holding a line break is rejected. A
    /// target isn't a format, so `#` stays as it is. Killing the
    /// session this client is attached to may throw `.sessionUnavailable` even
    /// though the kill succeeded: tmux sends `%exit` and closes before it replies.
    func killSession(named name: String) async throws {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else {
            throw TmuxCommandError.invalidCommand
        }
        let quoted = name.replacingOccurrences(of: "'", with: #"'\''"#)
        _ = try await run("kill-session -t '=\(quoted)'")
    }

    /// Renames the session this client is attached to, and returns the name tmux gave it: tmux may
    /// change characters it can't keep (`.` and `:` become `_`). Throws `.invalidCommand`, with nothing
    /// sent, for a name that can't be one tmux word on one line.
    /// The session is renamed once `rename-session` succeeds: a read-back that fails then gives the name asked
    /// for as tmux keeps it. The topology takes the new name at once.
    func renameSession(to name: String) async throws -> String {
        guard Self.isValidWindowName(name) else { throw TmuxCommandError.invalidCommand }
        _ = try await run("rename-session -- \(Self.literalName(name))")
        var renamed = Self.sessionName(keeping: name)
        do {
            let readBack = try await run("display-message -p '#{session_name}'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !readBack.isEmpty { renamed = readBack }
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.warning(.tmux, "renameSession.readBackFailed", ["domain": nsError.domain, "code": nsError.code])
        }
        adoptSessionRename(to: renamed)
        return renamed
    }

    /// `name` as tmux keeps a session's name: a `.` or `:` in it becomes `_`.
    nonisolated static func sessionName(keeping name: String) -> String {
        String(name.map { $0 == "." || $0 == ":" ? "_" : $0 })
    }

    /// Republishes the topology under the session's new name, which GhosttyKit doesn't report.
    private func adoptSessionRename(to name: String) {
        queue.async { [self] in
            guard let current = topology, current.sessionName != name else { return }
            sessionRename = SessionRename(
                from: sessionRename?.from ?? current.sessionName, to: name, windowIDs: Set(current.windows.map(\.id))
            )
            let snapshot = TopologySnapshot(
                sessionName: name, windows: current.windows, panes: current.panes, activeWindowID: current.activeWindowID
            )
            topology = snapshot
            topologyRevision &+= 1
            DispatchQueue.main.async { self.callbacks.onTopology(snapshot) }
        }
    }

    /// Kills the session this client is attached to by its id (`$N`), which a rename leaves as it was. Like
    /// `killSession(named:)` it may throw `.sessionUnavailable` though the kill succeeded.
    func killCurrentSession() async throws {
        let id = try await currentSessionID()
        guard id.count > 1, id.first == "$", id.dropFirst().allSatisfy(\.isNumber) else {
            throw TmuxCommandError.invalidCommand
        }
        _ = try await run("kill-session -t '\(id)'")
    }

    /// The names of the other clients attached to this client's session.
    func otherClientNames() async throws -> [String] {
        let own = try await run("display-message -p '#{client_name}\t#{session_id}'")
        guard let (ownName, ownSession) = Self.clientAndSession(own.split(whereSeparator: \.isNewline).first) else {
            return []
        }
        let listing = try await run("list-clients -F '#{client_name}\t#{session_id}'")
        return listing.split(whereSeparator: \.isNewline).compactMap { line in
            guard let (name, session) = Self.clientAndSession(line),
                  session == ownSession, name != ownName
            else { return nil }
            return name
        }
    }

    private static func clientAndSession(_ line: Substring?) -> (String, String)? {
        guard let line else { return nil }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
        return (String(fields[0]), String(fields[1]))
    }

    /// Detaches the client called exactly `name`. The name is a target, so it is single-quoted with a
    /// quote in it written `'\''` and `#` stays as it is; an empty one or one holding a line break is rejected.
    func detachClient(named name: String) async throws {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else {
            throw TmuxCommandError.invalidCommand
        }
        let quoted = name.replacingOccurrences(of: "'", with: #"'\''"#)
        _ = try await run("detach-client -t '\(quoted)'")
    }

    /// The id (`$N`) of the session this client is attached to.
    func currentSessionID() async throws -> String {
        try await run("display-message -p '#{session_id}'").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// tmux's own window numbers, by window ID.
    func windowIndexes() async throws -> [TmuxWindowID: Int] {
        let body = try await run("list-windows -F '#{window_id} #{window_index}'")
        var indexes: [TmuxWindowID: Int] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2,
                  fields[0].hasPrefix("@"),
                  let id = UInt64(fields[0].dropFirst()),
                  let index = Int(fields[1])
            else { continue }
            indexes[TmuxWindowID(id)] = index
        }
        return indexes
    }

    /// Whether tmux would parse `command` to no command at all: it is blank,
    /// or its first word starts a comment.
    static func isEmptyOrComment(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    /// Whether tmux's parser would split `command` at a `;`: one outside
    /// single and double quotes and not escaped with a backslash. Inside
    /// single quotes a backslash is literal; elsewhere it escapes the next
    /// character.
    static func containsCommandSeparator(_ command: String) -> Bool {
        enum Quote { case none, single, double }
        var quote = Quote.none
        var escaped = false
        for character in command {
            if escaped {
                escaped = false
                continue
            }
            switch (quote, character) {
            case (.single, "'"):
                quote = .none
            case (.single, _):
                break
            case (_, "\\"):
                escaped = true
            case (.double, "\""):
                quote = .none
            case (.double, _):
                break
            case (.none, "'"):
                quote = .single
            case (.none, "\""):
                quote = .double
            case (.none, ";"):
                return true
            case (.none, _):
                break
            }
        }
        return false
    }

    private func submitNavigation(_ intent: NavigationIntent) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else {
            deferredNavigationIntent = intent
            return
        }
        deferredNavigationIntent = nil
        evaluateNavigation(intent, drainOutbound: true)
    }

    /// Submits the zoom changes the multi-pane zoom default asks of the
    /// current topology's windows, one command line per window. They change
    /// no window's panes or selection, so navigation doesn't wait for them.
    private func applyZoomDefault(afterSettingChange: Bool) {
        preconditionOnWriterQueue()
        guard let topology,
              let windowIDs = zoomDefault?.windowIDsNeedingChange(
                  in: topology,
                  zoomingWindowIDs: Set(zoomsInFlight.keys),
                  afterSettingChange: afterSettingChange
              ),
              let zoomsWindows = zoomDefault?.isEnabled
        else { return }
        for windowID in windowIDs {
            defaultZoomsBeforeChoices?[windowID] = zoomsWindows
            _ = admitZoomGroup(
                zoomsWindows
                    ? zoomCommands.ensureZoomed(windowID: windowID)
                    : zoomCommands.ensureUnzoomed(windowID: windowID),
                request: .zoomPane,
                completion: { _ in .unsettledAction(.zoomPane) }
            )
        }
    }

    private func clearSatisfiedMutationBarrier() {
        preconditionOnWriterQueue()
        guard let requiredRevision = successfulMutationRequiredAfterRevision,
              topologyRevision > requiredRevision
        else { return }
        successfulMutationRequiredAfterRevision = nil
    }

    private func clearSatisfiedViewportClaim() {
        preconditionOnWriterQueue()
        if activeViewportMatchesClientSize {
            viewportClaimAwaitingTopology = false
        }
    }

    private func admitDeferredMutationsIfPossible() {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else { return }
        guard let deferredNavigationIntent else { return }
        self.deferredNavigationIntent = nil
        // Native command admission is callback-safe. Outbound consume is not;
        // the enclosing pump drains once after feed returns.
        evaluateNavigation(deferredNavigationIntent, drainOutbound: false)
    }

    private func evaluateNavigation(
        _ intent: NavigationIntent,
        drainOutbound: Bool
    ) {
        switch intent {
        case .pane(let paneID):
            enqueuePaneSelection(
                paneID,
                drainOutbound: drainOutbound
            )
        case .window(let windowID, let preferredPaneID):
            enqueueWindowSelection(
                windowID: windowID,
                preferredPaneID: preferredPaneID,
                drainOutbound: drainOutbound
            )
        case .zoom(let paneID, let desired, let byUser):
            enqueueSetPaneZoomed(
                paneID,
                desired: desired,
                byUser: byUser,
                drainOutbound: drainOutbound
            )
        }
    }

    private func window(containing paneID: TmuxPaneID) -> WindowInfo? {
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID })
        else { return nil }
        return topology.windows.first(where: { $0.id == pane.windowID })
    }

    private func enqueueSetPaneZoomed(
        _ paneID: TmuxPaneID,
        desired: Bool,
        byUser: Bool,
        drainOutbound: Bool
    ) {
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.zoomPane)
            return
        }
        let claimedViewport = admitActiveViewportClaimIfNeeded()
        let hasSibling = topology.panes.contains {
            $0.windowID == window.id && $0.id != paneID
        }
        // While a zoom command line for the window is unanswered, the topology
        // isn't the zoom tmux will have when this one runs.
        let matches = window.zoomed == desired && zoomsInFlight[window.id] == nil
        guard (!desired || hasSibling), !matches else {
            if claimedViewport, drainOutbound { _ = self.drainOutbound() }
            return
        }
        // A pinch zooms in on the pane it is given, which the screen passes as the active one.
        let group = switch (desired, byUser) {
        case (true, true): zoomCommands.userZoomed(windowID: window.id, paneID: paneID)
        case (true, false): zoomCommands.ensureZoomed(windowID: window.id, paneID: paneID)
        case (false, true): zoomCommands.userUnzoomed(windowID: window.id)
        case (false, false): zoomCommands.ensureUnzoomed(windowID: window.id)
        }
        guard admitZoomGroup(
            group,
            request: .zoomPane,
            // A pinch changes no pane or selection, so the next gesture need not wait for its topology:
            // a pinch out right after a pinch in still goes, and the last gesture decides.
            completion: { _ in
                byUser ? .unsettledAction(.zoomPane) : .action(.zoomPane, topologyRevisionAtSubmission: topologyRevision)
            }
        ) else { return }
        if drainOutbound { _ = self.drainOutbound() }
    }

    private func enqueuePaneClosure(_ paneID: TmuxPaneID) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement else {
            reportRequestFailure(.closePane)
            return
        }
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.closePane)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()

        guard zoomAfterSentLines(of: window) else {
            submitCommandOnWriter(
                command: "kill-pane -t %\(paneID.rawValue)",
                request: .closePane,
                drainOutbound: true
            )
            return
        }
        // tmux unzooms a window to close one of its panes, so the line zooms
        // it again. Only the kill is the user's request: if it closes the
        // window, what follows has nothing to act on and fails unseen.
        let paneCount = topology.panes.lazy.filter { $0.windowID == window.id }.count
        guard admitZoomGroup(
            zoomCommands.closePaneOfZoomedWindow(
                paneID: paneID,
                windowID: window.id,
                leavesSeveralPanes: paneCount > 2
            ),
            request: .closePane,
            completion: { index in
                index == 0 ? .action(.closePane, topologyRevisionAtSubmission: topologyRevision) : nil
            }
        ) else { return }
        _ = drainOutbound()
    }

    private func enqueueWindowClosure(_ windowID: TmuxWindowID) {
        preconditionOnWriterQueue()
        guard !awaitingTopologyMutationSettlement,
              topology?.windows.contains(where: { $0.id == windowID }) == true
        else {
            reportRequestFailure(.closeWindow)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()
        submitCommandOnWriter(
            command: "kill-window -t @\(windowID.rawValue)",
            request: .closeWindow,
            drainOutbound: true
        )
    }

    private func enqueuePaneSelection(
        _ paneID: TmuxPaneID,
        drainOutbound: Bool
    ) {
        preconditionOnWriterQueue()
        guard let topology,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else {
            reportRequestFailure(.selectPane)
            return
        }
        if topology.activeWindowID != window.id {
            enqueueWindowSelection(
                windowID: window.id,
                preferredPaneID: paneID,
                drainOutbound: drainOutbound
            )
            return
        }

        let claimedViewport = admitActiveViewportClaimIfNeeded()
        guard window.activePaneID != paneID else {
            if claimedViewport, drainOutbound { _ = self.drainOutbound() }
            return
        }
        submitPaneSelectionOnWriter(paneID, in: window, request: .selectPane, drainOutbound: drainOutbound)
    }

    private func enqueueWindowSelection(
        windowID: TmuxWindowID,
        preferredPaneID: TmuxPaneID?,
        drainOutbound: Bool
    ) {
        preconditionOnWriterQueue()
        guard let topology,
              let window = topology.windows.first(where: { $0.id == windowID })
        else {
            reportRequestFailure(.selectWindow)
            return
        }
        let paneID = preferredPaneID ?? window.activePaneID
        if topology.activeWindowID == windowID {
            let claimedViewport = admitActiveViewportClaimIfNeeded()
            guard let paneID else {
                if claimedViewport, drainOutbound { _ = self.drainOutbound() }
                return
            }
            guard window.activePaneID != paneID else {
                if claimedViewport, drainOutbound { _ = self.drainOutbound() }
                return
            }
            submitPaneSelectionOnWriter(paneID, in: window, request: .selectWindow, drainOutbound: drainOutbound)
            return
        }

        if let preferredPaneID,
           !topology.panes.contains(where: {
               $0.id == preferredPaneID && $0.windowID == windowID
           }) {
            reportRequestFailure(.selectWindow)
            return
        }
        let commands = Self.crossWindowSelectionCommands(
            windowID: windowID,
            activePaneID: window.activePaneID,
            preferredPaneID: preferredPaneID
        )

        if commands.count == 1 {
            submitCommandOnWriter(
                command: commands[0],
                request: .selectWindow,
                drainOutbound: drainOutbound
            )
        } else {
            submitCommandGroupOnWriter(
                commands: commands,
                request: .selectWindow,
                drainOutbound: drainOutbound
            )
        }
    }

    private var hasOutstandingTopologyMutation: Bool {
        requestsByToken.values.contains {
            guard case .action(let request, _) = $0 else { return false }
            return requestMutatesTopology(request)
        }
    }

    private var hasOutstandingViewportClaim: Bool {
        requestsByToken.values.contains {
            guard case .viewportClaim = $0 else { return false }
            return true
        }
    }

    private var activeViewportMatchesClientSize: Bool {
        guard let clientSize,
              let topology,
              let activeWindowID = topology.activeWindowID,
              let activeWindow = topology.windows.first(where: {
                  $0.id == activeWindowID
              })
        else { return false }
        return activeWindow.width == clientSize.cols
            && activeWindow.height == clientSize.rows
    }

    private var awaitingTopologyMutationSettlement: Bool {
        hasOutstandingTopologyMutation
            || successfulMutationRequiredAfterRevision != nil
    }

    private func requestMutatesTopology(_ request: Request) -> Bool {
        switch request {
        case .newWindow, .splitPane, .closePane, .closeWindow,
             .selectWindow, .selectPane, .zoomPane, .joinPane, .selectLayout:
            true
        case .copyMode, .setClientSize, .sendInput, .renameWindow, .resizePane,
             .moveWindow, .swapWindow, .renamePane:
            false
        }
    }

    @discardableResult
    private func admitActiveViewportClaimIfNeeded() -> Bool {
        admitActiveViewportClaim(force: false)
    }

    @discardableResult
    private func admitActiveViewportClaim(force: Bool) -> Bool {
        preconditionOnWriterQueue()
        guard let client,
              outboundSink != nil,
              !shuttingDown,
              let clientSize,
              let topology,
              let activeWindowID = topology.activeWindowID,
              let activeWindow = topology.windows.first(where: {
                  $0.id == activeWindowID
              })
        else { return false }

        let viewportMatches = activeWindow.width == clientSize.cols
            && activeWindow.height == clientSize.rows
        if viewportMatches {
            viewportClaimAwaitingTopology = false
            if !force { return false }
        }
        guard !viewportClaimAwaitingTopology,
              !hasOutstandingViewportClaim
        else { return false }

        // Resolve the current window on tmux so a viewport claim cannot
        // undo navigation while our topology snapshot is still stale.
        let (result, token) = enqueueCommandTokenOnWriter(
            "select-window",
            client: client
        )
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED
                || result == GHOSTTY_TMUX_RESULT_CLOSED {
                handleClientFailure(result)
            }
            return false
        }
        requestsByToken[token] = .viewportClaim
        return true
    }

    static func crossWindowSelectionCommands(
        windowID: TmuxWindowID,
        activePaneID: TmuxPaneID?,
        preferredPaneID: TmuxPaneID?
    ) -> [String] {
        let selectWindow = "select-window -t @\(windowID.rawValue)"
        guard let preferredPaneID,
              preferredPaneID != activePaneID
        else { return [selectWindow] }
        // The pane first: tmux makes it its window's active pane without showing the window, so the window shows
        // with it. The other way, tmux shows the window's old active pane first, a round trip before the chosen one.
        return [selectPaneCommand(preferredPaneID), selectWindow]
    }

    /// Selects another pane of `window`, the active one. In a zoomed window tmux widens the pane to the window, which
    /// the tmux client can't follow: it recaptured the pane once the layout came, a round trip after the switch, and
    /// drew the program's reprint (Ink's, for the new width) only after that capture. The recapture goes in the same
    /// write as the switch instead, so tmux captures the pane right after switching, the replies come with the layout,
    /// and the reprint draws as it arrives. When the client can't recapture the pane yet (a resize or the pane's own
    /// recapture in flight), the switch goes alone and the client recaptures the pane after the layout, as before.
    private func submitPaneSelectionOnWriter(
        _ paneID: TmuxPaneID,
        in window: WindowInfo,
        request: Request,
        drainOutbound: Bool
    ) {
        guard admitCommandOnWriter(command: Self.selectPaneCommand(paneID), request: request) else { return }
        if window.zoomed, let client {
            let result = ghostty_tmux_client_refresh_pane(client, paneID.rawValue)
            if result != GHOSTTY_TMUX_RESULT_OK {
                VoiceMuxLog.info(.tmux, "pane.switchRecaptureDeferred", [
                    "pane": paneID.rawValue, "result": String(describing: result),
                ])
            }
        }
        if drainOutbound { _ = self.drainOutbound() }
    }

    /// Keeps the window's zoom if it has one, on the selected pane, and
    /// creates none, whatever zoom an out-of-date topology shows.
    private static func selectPaneCommand(_ paneID: TmuxPaneID) -> String {
        "select-pane -Z -t %\(paneID.rawValue)"
    }

    private func enqueueOnWriter(command: String, request: Request) {
        submitCommandOnWriter(command: command, request: request, drainOutbound: true)
    }

    private func submitCommandOnWriter(
        command: String,
        request: Request,
        drainOutbound: Bool
    ) {
        guard admitCommandOnWriter(command: command, request: request) else { return }
        if drainOutbound { _ = self.drainOutbound() }
    }

    private func admitCommandOnWriter(command: String, request: Request) -> Bool {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            reportRequestFailure(request)
            return false
        }
        let (result, token) = enqueueCommandTokenOnWriter(command, client: client)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            reportImmediateFailure(result, request: request)
            return false
        }
        requestsByToken[token] = .action(request, topologyRevisionAtSubmission: topologyRevision)
        return true
    }

    /// The tmux client sends the resize and applies tmux's resize of each
    /// pane to its terminal when the reply arrives.
    private func admitClientSizeOnWriter(_ size: ClientSize) -> Bool {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            reportRequestFailure(.setClientSize)
            return false
        }
        let result = ghostty_tmux_client_set_client_size(
            client,
            UInt16(size.cols),
            UInt16(size.rows)
        )
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            reportImmediateFailure(result, request: .setClientSize)
            return false
        }
        VoiceMuxLog.info(.tmux, "clientSize.sent", ["cols": size.cols, "rows": size.rows])
        Self.signposter.emitEvent("Client size", "\(size.cols)x\(size.rows)")
        return true
    }

    private func submitPaneQueryOnWriter(
        _ query: PaneQuery,
        paneID: TmuxPaneID,
        completion: @escaping @Sendable (
            Result<String, PaneCurrentDirectoryError>
        ) -> Void
    ) {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            completion(.failure(isConnectionLost ? .connectionLost : .sessionUnavailable))
            return
        }
        guard retainedPaneIDs.contains(paneID) else {
            completion(.failure(.paneUnavailable))
            return
        }

        let command = "display-message -p -t %\(paneID.rawValue) '\(query.format)'"
        let (result, token) = enqueueCommandTokenOnWriter(command, client: client)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            completion(.failure(.commandFailed(String(describing: result))))
            if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED
                || result == GHOSTTY_TMUX_RESULT_CLOSED {
                handleClientFailure(result)
            }
            return
        }
        requestsByToken[token] = .paneCurrentDirectory(query, completion)
        _ = drainOutbound()
    }

    private func submitCommandOnWriter(
        _ command: String,
        completion: @escaping @Sendable (Result<String, TmuxCommandError>) -> Void
    ) {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown, isAttached else {
            completion(.failure(isConnectionLost ? .connectionLost : .sessionUnavailable))
            return
        }
        let (result, token) = enqueueCommandTokenOnWriter(command, client: client)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            completion(.failure(Self.commandError(forEnqueueResult: result)))
            failClientIfUnusable(result)
            return
        }
        requestsByToken[token] = .commandReply(completion)
        _ = drainOutbound()
    }

    private func enqueueCommandTokenOnWriter(
        _ command: String,
        client: ghostty_tmux_client_t
    ) -> (ghostty_tmux_result_e, UInt64) {
        preconditionOnWriterQueue()
        var token: UInt64 = 0
        let result = command.utf8.withContiguousStorageIfAvailable { buffer in
            ghostty_tmux_client_enqueue_command(
                client,
                ghostty_tmux_bytes_s(ptr: buffer.baseAddress, len: buffer.count),
                &token
            )
        } ?? Array(command.utf8).withUnsafeBufferPointer { buffer in
            ghostty_tmux_client_enqueue_command(
                client,
                ghostty_tmux_bytes_s(ptr: buffer.baseAddress, len: buffer.count),
                &token
            )
        }
        return (result, token)
    }

    private func enqueueGroupOnWriter(commands: [String], request: Request) {
        submitCommandGroupOnWriter(
            commands: commands,
            request: request,
            drainOutbound: true
        )
    }

    private func submitCommandGroupOnWriter(
        commands: [String],
        request: Request,
        drainOutbound: Bool
    ) {
        let completion = OutstandingRequest.action(request, topologyRevisionAtSubmission: topologyRevision)
        guard admitCommandGroupOnWriter(
            commands.map { (command: $0, completion: completion) },
            request: request
        ) != nil else { return }
        if drainOutbound { _ = self.drainOutbound() }
    }

    /// Admits one command line for a window's zoom. `completion` gives each
    /// member before the readback what its reply completes, nil for none; the
    /// readback updates which zooms are VoiceMux's. The window has a zoom in
    /// flight until tmux answers the line's last member.
    private func admitZoomGroup(
        _ group: TmuxZoomCommands.Group,
        request: Request?,
        completion: (_ memberIndex: Int) -> OutstandingRequest?
    ) -> Bool {
        let readbackIndex = group.readsBack ? group.commands.count - 1 : nil
        let members = group.commands.enumerated().map {
            index, command -> (command: String, completion: OutstandingRequest?) in
            (command, index == readbackIndex ? .zoomReadback(group.windowID) : completion(index))
        }
        guard let lastToken = admitCommandGroupOnWriter(members, request: request) else { return false }
        let earlier = zoomsInFlight[group.windowID]
        zoomsInFlight[group.windowID] = ZoomInFlight(
            lastToken: lastToken,
            mayClaim: group.claims || earlier?.mayClaim == true,
            endsZoomed: group.endsZoomed ?? earlier?.endsZoomed
        )
        return true
    }

    /// The zoom a window has once tmux has run what was already sent for it:
    /// a split or close decided from the topology alone would undo a zoom
    /// tmux runs first.
    private func zoomAfterSentLines(of window: WindowInfo) -> Bool {
        zoomsInFlight[window.id]?.endsZoomed ?? window.zoomed
    }

    /// Admits one command line, with what each member's reply completes;
    /// returns the last member's token. A failure to admit it is `request`'s.
    private func admitCommandGroupOnWriter(
        _ members: [(command: String, completion: OutstandingRequest?)],
        request: Request?
    ) -> UInt64? {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            if let request { reportRequestFailure(request) }
            return nil
        }
        let encoded = members.map { Array($0.command.utf8) }
        var tokens = Array(repeating: UInt64(0), count: members.count)
        let result = withBorrowedCommandBytes(encoded, index: 0, bytes: []) { bytes in
            bytes.withUnsafeBufferPointer { commandBuffer in
                tokens.withUnsafeMutableBufferPointer { tokenBuffer in
                    ghostty_tmux_client_enqueue_command_group(
                        client,
                        commandBuffer.baseAddress,
                        commandBuffer.count,
                        tokenBuffer.baseAddress
                    )
                }
            }
        }
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            if let request {
                reportImmediateFailure(result, request: request)
            } else {
                failClientIfUnusable(result)
            }
            return nil
        }
        for (member, token) in zip(members, tokens) {
            if let completion = member.completion { requestsByToken[token] = completion }
        }
        return tokens.last
    }

    private func withBorrowedCommandBytes<Result>(
        _ commands: [[UInt8]],
        index: Int,
        bytes: [ghostty_tmux_bytes_s],
        body: ([ghostty_tmux_bytes_s]) -> Result
    ) -> Result {
        guard index < commands.count else { return body(bytes) }
        return commands[index].withUnsafeBufferPointer { buffer in
            withBorrowedCommandBytes(
                commands,
                index: index + 1,
                bytes: bytes + [ghostty_tmux_bytes_s(ptr: buffer.baseAddress, len: buffer.count)],
                body: body
            )
        }
    }

    // MARK: Helpers

    private func publishState(_ next: SessionState) {
        preconditionOnWriterQueue()
        guard state != next else { return }
        publishPendingTopology()
        VoiceMuxLog.info(.tmux, "state", ["state": "\(next)", "from": "\(state)"])
        state = next
        DispatchQueue.main.async { self.callbacks.onState(next) }
    }

    private func handleClientFailure(_ result: ghostty_tmux_result_e) {
        preconditionOnWriterQueue()
        guard !shuttingDown else { return }
        VoiceMuxLog.error(.tmux, "client.failed", ["result": result.rawValue, "state": "\(state)"])
        failOutstandingPaneDirectoryQueries(with: .sessionUnavailable)
        failPendingKittyRestores()
        failOutstandingCommandReplies()
        failOutstandingTrackedInput()
        deferredNavigationIntent = nil
        successfulMutationRequiredAfterRevision = nil
        viewportClaimAwaitingTopology = false
        switch result {
        case GHOSTTY_TMUX_RESULT_OUT_OF_MEMORY:
            publishState(.detached(.outOfMemory))
        case GHOSTTY_TMUX_RESULT_CLOSED:
            if case .closed = state { return }
            if case .detached = state { return }
            publishState(.detached(.channelAborted))
        default:
            publishState(.detached(.channelAborted))
        }
    }

    private func reportImmediateFailure(_ result: ghostty_tmux_result_e, request: Request) {
        preconditionOnWriterQueue()
        guard result != GHOSTTY_TMUX_RESULT_OK else { return }
        reportRequestFailure(request)
        failClientIfUnusable(result)
    }

    private func failClientIfUnusable(_ result: ghostty_tmux_result_e) {
        if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED || result == GHOSTTY_TMUX_RESULT_CLOSED {
            handleClientFailure(result)
        }
    }

    private func reportRequestFailure(_ request: Request) {
        VoiceMuxLog.warning(.tmux, "request.failed", ["request": "\(request)", "state": "\(state)"])
        DispatchQueue.main.async { self.callbacks.onRequestFailed(request) }
    }

    private func paneQueryResult(
        _ query: PaneQuery,
        for completion: ghostty_tmux_command_completion_s
    ) -> Result<String, PaneCurrentDirectoryError> {
        switch completion.status {
        case GHOSTTY_TMUX_COMMAND_SUCCESS:
            let value = decodeTmuxString(completion.body)
                .trimmingCharacters(in: .newlines)
            let isValid = switch query {
            case .currentDirectory:
                value.hasPrefix("/") && !value.contains("\0") && !value.contains("\n") && !value.contains("\r")
            case .currentCommand:
                !value.isEmpty && !value.unicodeScalars.contains { $0.properties.generalCategory == .control }
            }
            guard isValid else { return .failure(.invalidResponse) }
            return .success(value)
        case GHOSTTY_TMUX_COMMAND_SKIPPED:
            return .failure(.commandSkipped)
        case GHOSTTY_TMUX_COMMAND_ERROR_BLOCK:
            let detail = decodeTmuxString(completion.body)
                .trimmingCharacters(in: .newlines)
            return .failure(.commandFailed(detail))
        default:
            return .failure(.invalidResponse)
        }
    }

    private func outstandingPaneDirectoryQueries() -> [
        @Sendable (Result<String, PaneCurrentDirectoryError>) -> Void
    ] {
        requestsByToken.values.compactMap {
            guard case .paneCurrentDirectory(_, let completion) = $0 else { return nil }
            return completion
        }
    }

    private func failOutstandingPaneDirectoryQueries(
        with error: PaneCurrentDirectoryError
    ) {
        preconditionOnWriterQueue()
        let completions = outstandingPaneDirectoryQueries()
        requestsByToken = requestsByToken.filter {
            guard case .paneCurrentDirectory = $0.value else { return true }
            return false
        }
        completions.forEach { $0(.failure(error)) }
    }

    /// Whether the session can carry a command: not detached or closed, so
    /// nothing is written onto a link that has already ended.
    private var isAttached: Bool {
        switch state {
        case .detached, .closed: return false
        case .attaching, .syncing, .ready: return true
        }
    }

    private static func commandError(
        forEnqueueResult result: ghostty_tmux_result_e
    ) -> TmuxCommandError {
        switch result {
        case GHOSTTY_TMUX_RESULT_INVALID_COMMAND:
            return .invalidCommand
        case GHOSTTY_TMUX_RESULT_NOT_READY, GHOSTTY_TMUX_RESULT_CLOSED:
            return .sessionUnavailable
        default:
            return .commandUnanswered("tmux didn't accept the command.")
        }
    }

    private func commandReplyResult(
        for completion: ghostty_tmux_command_completion_s
    ) -> Result<String, TmuxCommandError> {
        switch completion.status {
        case GHOSTTY_TMUX_COMMAND_SUCCESS:
            var body = decodeTmuxString(completion.body)
            if body.hasSuffix("\n") { body.removeLast() }
            return .success(body)
        case GHOSTTY_TMUX_COMMAND_ERROR_BLOCK:
            let detail = decodeTmuxString(completion.body)
                .trimmingCharacters(in: .newlines)
            // tmux's own message; the command, which can hold typed text, isn't logged.
            VoiceMuxLog.warning(.tmux, "command.failed", ["tmux": detail])
            return .failure(.commandFailed(detail))
        case GHOSTTY_TMUX_COMMAND_SKIPPED:
            return .failure(.commandUnanswered("tmux skipped the command."))
        default:
            return .failure(.commandUnanswered("tmux sent an unrecognized reply."))
        }
    }

    private func outstandingCommandReplies() -> [
        @Sendable (Result<String, TmuxCommandError>) -> Void
    ] {
        requestsByToken.values.compactMap {
            guard case .commandReply(let completion) = $0 else { return nil }
            return completion
        }
    }

    private func failOutstandingCommandReplies(with error: TmuxCommandError = .sessionUnavailable) {
        preconditionOnWriterQueue()
        let completions = outstandingCommandReplies()
        requestsByToken = requestsByToken.filter {
            guard case .commandReply = $0.value else { return true }
            return false
        }
        completions.forEach { $0(.failure(error)) }
    }

    /// Whether `reason` lost the connection to tmux, rather than tmux ending the client: the session goes on in
    /// tmux, so a command running in it keeps running.
    private static func losesConnection(_ reason: DetachReason) -> Bool {
        reason == .transportClosed || reason == .keepaliveTimeout || reason == .pathChanged
    }

    /// The connection to tmux was lost and nothing has shut this controller down since.
    private var isConnectionLost: Bool {
        guard !shuttingDown, case .detached(let reason?) = state else { return false }
        return Self.losesConnection(reason)
    }

    private func outstandingTrackedInputCompletions() -> [@Sendable (Bool) -> Void] {
        requestsByToken.values.compactMap {
            guard case .trackedInput(let completion) = $0 else { return nil }
            return completion
        }
    }

    private func failOutstandingTrackedInput() {
        preconditionOnWriterQueue()
        roundTripStarts.removeAll()
        let completions = outstandingTrackedInputCompletions()
        requestsByToken = requestsByToken.filter {
            guard case .trackedInput = $0.value else { return true }
            return false
        }
        completions.forEach { $0(false) }
    }

    private func preconditionOnWriterQueue() {
        dispatchPrecondition(condition: .onQueue(queue))
    }

    private func activePaneID(in topology: TopologySnapshot?) -> TmuxPaneID? {
        guard let topology, let windowID = topology.activeWindowID else { return nil }
        return topology.windows.first(where: { $0.id == windowID })?.activePaneID
    }

}

private struct TopologyAccumulator {
    var windows: [TmuxSessionController.WindowInfo] = []
    var panes: [TmuxSessionController.PaneInfo] = []

    mutating func append(_ record: ghostty_tmux_topology_record_s) {
        switch record.tag {
        case GHOSTTY_TMUX_TOPOLOGY_WINDOW:
            let window = record.value.window
            windows.append(TmuxSessionController.WindowInfo(
                id: TmuxWindowID(window.id),
                name: decodeTmuxString(window.name),
                active: window.active,
                zoomed: window.zoomed,
                width: Self.uint32(window.width),
                height: Self.uint32(window.height),
                activePaneID: TmuxPaneID(window.active_pane_id)
            ))
        case GHOSTTY_TMUX_TOPOLOGY_PANE:
            let pane = record.value.pane
            panes.append(TmuxSessionController.PaneInfo(
                id: TmuxPaneID(pane.id),
                windowID: TmuxWindowID(pane.window_id),
                x: Self.uint32(pane.x),
                y: Self.uint32(pane.y),
                width: Self.uint32(pane.width),
                height: Self.uint32(pane.height),
                currentCommand: decodeTmuxString(pane.current_command),
                currentPath: decodeTmuxString(pane.current_path),
                phase: pane.phase == GHOSTTY_TMUX_PANE_LIVE ? .live : .hydrating
            ))
        default:
            break
        }
    }

    private static func uint32(_ value: Int) -> UInt32 {
        UInt32(clamping: value)
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
