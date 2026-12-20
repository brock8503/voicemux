import Foundation
import GhosttyKit
import OSLog

func decodeTmuxString(_ bytes: ghostty_tmux_bytes_s) -> String {
    guard let pointer = bytes.ptr, bytes.len > 0 else { return "" }
    return String(
        decoding: UnsafeBufferPointer(start: pointer, count: bytes.len),
        as: UTF8.self
    )
}

/// Queue-confined host for Ghostty's sans-I/O tmux control client.
///
/// The SSH transport owns the wire. This type owns protocol parsing, copied
/// topology, command correlation, canonical pane-terminal handoff, and the
/// borrowed renderer handles used to notify retained pane surfaces directly.
/// Every libghostty call for one client runs on `queue`.
final class TmuxSessionController: @unchecked Sendable {
    /// For Instruments: each client size sent to tmux, next to the redraw holds and Ghostty's frame signposts.
    static let signposter = OSSignposter(subsystem: "io.github.brock8503.voicemux", category: .pointsOfInterest)

    enum NavigationIntent {
        case pane(TmuxPaneID)
        case window(TmuxWindowID, preferredPaneID: TmuxPaneID?)
        case zoom(TmuxPaneID, desired: Bool, byUser: Bool)
    }

    enum OutstandingRequest {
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
    struct ZoomInFlight {
        let lastToken: UInt64
        /// A line still unanswered for the window may have claimed its zoom.
        let mayClaim: Bool
        /// Whether the window is zoomed once tmux has run every line sent for
        /// it, if one of them sets its zoom.
        let endsZoomed: Bool?
    }

    let queue: DispatchQueue

    let callbacks: Callbacks
    /// Whose zooms this client marks on their windows; nil records none.
    let zoomOwner: TmuxZoomOwner?
    let zoomCommands: TmuxZoomCommands
    /// The multi-pane zoom default; nil until it is first set, and again once
    /// VoiceMux's zooms are released, applying none.
    var zoomDefault: TmuxMultipaneZoomDefaultPolicy?
    /// The windows whose zoom is VoiceMux's, as tmux last read their zoom and
    /// mark back. Nothing sent changes it until its reply says so.
    var ownedZoomWindowIDs: Set<TmuxWindowID> = []
    /// The zoom each window ends with by the default's lines sent before the
    /// attach's choices reply, which may undo a user's earlier pinch.
    var defaultZoomsBeforeChoices: [TmuxWindowID: Bool]? = [:]
    var zoomsInFlight: [TmuxWindowID: ZoomInFlight] = [:]
    var didQueryZoomMarks = false
    var client: ghostty_tmux_client_t?
    /// The client, after `shutdown`, while a reconnect's controller may still take its kitty uploads
    /// (`takeKittyImages`). Nothing else reads it: it is fed nothing and sends nothing.
    var clientKeptForSuccessor: ghostty_tmux_client_t?
    /// Whether this controller ever made its client, so a successor tells one that never connected (whose own
    /// predecessor still has the uploads) from one whose client is gone.
    var madeClient = false
    /// The tmux server and session the transport attached to, which a successor's must match to take the uploads.
    var attachedServer: TmuxServerIdentity?
    /// The server and session tmux named when asked after the attach, for a session the launch script created.
    var queriedServer: TmuxServerIdentity?
    /// Frees a kept client the successor never came for (`kittyDonorHoldLimit`).
    var kittyDonorHoldTimer: DispatchSourceTimer?
    let kittyDonorHoldLimit: DispatchTimeInterval
    /// Guards `kittyPredecessor`, `kittyDonorClaims` and `isHeldForSuccessor`, which a successor's init and its
    /// writer queue reach as well as this controller's.
    let kittyDonorLock = NSLock()
    /// The panes whose clearing chunk is fed and not yet caught up with on main (`isClearUnheard`).
    let unheardClears = TmuxUnheardClears()
    /// The controller a reconnect replaces. tmux keeps no passthrough data, so the kitty images its panes were sent
    /// are taken from its client as this one starts, for this client's panes to send again as they hydrate. Held
    /// (with a claim on it) until then, so its client outlives its own shutdown; when it never made a client (a
    /// reconnect replaced before it connected), the uploads are still its own predecessor's, which it holds in turn.
    var kittyPredecessor: TmuxSessionController?
    /// Successors that may still take this controller's uploads.
    var kittyDonorClaims = 0
    /// `shutdown` ran while claimed, so the client and the predecessor are kept until the last claim goes.
    var isHeldForSuccessor = false
    var state: SessionState = .detached(nil)
    var topology: TopologySnapshot?
    /// This client's rename of its session: tmux's `%session-renamed` never reaches the topology GhosttyKit
    /// reports, so while GhosttyKit still says `from` the topology carries `to`, as the title and the composer's
    /// drafts need. GhosttyKit's topology has no session id, so `windowIDs`, the renamed session's windows (tmux
    /// numbers windows across the server), stand in for it: a session that shares none of them is another one,
    /// even one named `from`. Cleared once GhosttyKit reports another session or another name.
    var sessionRename: SessionRename?

    struct SessionRename {
        let from: String
        let to: String
        var windowIDs: Set<TmuxWindowID>
    }
    var clientSize: ClientSize?
    var retainedPaneIDs: Set<TmuxPaneID> = []
    var surfacesByPaneID: [TmuxPaneID: TerminalSurfaceHandle] = [:]
    /// Each pane's broken passthroughs as last logged, so each new break logs once.
    var loggedPassthroughBreaks: [TmuxPaneID: UInt32] = [:]
    /// Finds the full clears in the bytes `pump` feeds, across its chunks.
    var clearScanner = TmuxClearScanner()
    var switchOutputScanner = TmuxSwitchOutputScanner()
    var pauseScanner = TmuxPauseScanner()
    var kittyUploadScanner = TmuxKittyUploadScanner()
    /// Finds tmux saying the server's sessions changed, which GhosttyKit's client leaves alone.
    var sessionsChangedScanner = TmuxSessionsChangedScanner()
    /// Finds tmux renaming this client's session, which GhosttyKit's client never reports.
    var sessionRenameScanner = TmuxSessionRenameScanner()
    /// A move tmux made this client to another session: waiting to learn whether the session it left was killed, or
    /// ended because it was.
    var outsideSwitch: OutsideSwitch?
    /// Counts moves, so a wait that a later move replaced does nothing.
    var outsideSwitchGeneration = 0
    /// Takes other programs' sequences out of the panes' passthroughs before anything reads the stream.
    var passthroughFilter = TmuxPassthroughFilter()
    /// What the filter took out of each pane since it was last logged, and when that was.
    var passthroughCutsToLog: [TmuxPaneID: (cuts: TmuxPassthroughFilter.Cuts, since: ContinuousClock.Instant?)] = [:]
    let kittyImageKeeping: KittyImageKeeping?
    /// The kept uploads' scope for this attach, once its tmux server and session are known.
    var kittyCacheScope: KittyImageCacheScope?
    /// Where the fed stream stands, so a kept upload goes in only between tmux's own lines.
    var lineFraming = TmuxControlLineFraming()
    /// The sizes of each pane's hydration replies and of its output around them, for the log.
    var hydrationReplies = TmuxHydrationReplyMeter()
    /// Kept uploads read back for panes that show them missing, waiting for a line's start outside a reply.
    var pendingKittyRestores: [PendingKittyRestore] = []

    /// Kept uploads waiting to be fed for a pane, and who hears which pictures didn't come back once they are.
    struct PendingKittyRestore {
        let pane: TmuxPaneID
        let uploads: [KittySavedUpload]
        /// The pictures with no kept copy, reported as missing with any of `uploads` that can't be fed.
        let unrestored: Set<UInt32>
        let finish: (Set<UInt32>) -> Void

        func fail() { finish(unrestored.union(uploads.map(\.imageID))) }
    }
    var requestsByToken: [UInt64: OutstandingRequest] = [:]
    var deferredNavigationIntent: NavigationIntent?
    var successfulMutationRequiredAfterRevision: UInt64?
    var viewportClaimAwaitingTopology = false
    /// How long an answered claim or switch waits for the layout it should bring: another client can take the size
    /// back first, or tmux may change nothing, and no layout comes. Tests shorten it.
    var topologyWait: DispatchTimeInterval = .seconds(1)
    /// When the answered claim began waiting for its layout.
    var viewportClaimAwaitingSince: DispatchTime?
    /// Counts the answered switches' waits, so a wait's end lifts only its own barrier.
    var mutationBarrierWaits: UInt64 = 0
    var topologyRevision: UInt64 = 0
    /// Whether the client is taking a chunk from tmux (`pump`): the topologies it reports then wait for the next
    /// other action or the chunk's end (`pendingTopology`).
    var isFeeding = false
    /// The last topology of a run of them in one chunk, not yet on main. tmux 3.8's `select-pane -Z` unzooms the
    /// window, selects the pane and zooms it again in one write, and main drew the split between for a frame.
    var pendingTopology: PendingTopology?
    var outboundSink: (@Sendable (Data) -> Void)?
    var shuttingDown = false
    /// Panes whose program holds their drawing (synchronized output), each with the hold it was last seen to begin
    /// and when that hold times out.
    var renderHolds: [TmuxPaneID: RenderHold] = [:]
    /// Each pane's count of the holds its output began, as last reported, to tell when one began and ended between
    /// two reports.
    var renderHoldGenerations: [TmuxPaneID: UInt64] = [:]
    var renderHoldTimer: DispatchSourceTimer?
    /// Renderer wakes withheld after a clear until main hears of it (`holdWakes(afterClearing:)`), and their caps.
    var clearWakeHolds = TmuxClearWakeHolds()
    var clearWakeTimers: [TmuxPaneID: DispatchWorkItem] = [:]
    /// Whether a pane's output was fed in a chunk after its clear's, for main to tell the reprint's change.
    let clearChangeGate = TmuxClearChangeGate()
    var clearSyncHold = TmuxClearSyncHold()
    /// The active pane's changes, and a held one's (`notePaneHoldsRedraw`), reach main at most once a display frame.
    lazy var paneChangeCoalescer = TmuxPaneChangeCoalescer(queue: queue) { [callbacks] paneID in
        callbacks.onActivePaneChanged(paneID)
    }
    let renderHoldTimeout: DispatchTimeInterval

    /// The "Predict typing" setting, applied to each client as it is created.
    var predictsTyping = true
    var rttEstimator = TmuxRttEstimator()
    /// The round trip last given to the client, which predicts only at 30 ms or more.
    var pushedRttMilliseconds: UInt32?
    /// When each send-keys timed for the round trip was sent, by its token.
    var roundTripStarts: [UInt64: ContinuousClock.Instant] = [:]
    let roundTripClock = ContinuousClock()
    var predictionExpiry = TmuxPredictionExpiry()
    var predictionExpiryTimer: DispatchSourceTimer?

    struct RenderHold {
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

    struct PendingTopology {
        let snapshot: TopologySnapshot
        let removed: [TmuxPaneID]
        let becameReady: Bool
    }
}
