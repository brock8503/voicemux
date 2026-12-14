import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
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

    /// Frees the client `shutdown` kept, and lets go of this controller's own predecessor. When `expired`, no
    /// successor came for the uploads within `kittyDonorHoldLimit`.
    func releaseClientKeptForSuccessor(expired: Bool) {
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
            endClearWakes()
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
                forgetClearWake(of: paneID)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion() }
            }
        }
    }
}
