import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// Takes the replaced controller's kitty uploads before any pane of `created` hydrates, from the first
    /// controller back along the reconnects that made a client: one replaced before it connected passes its
    /// predecessor's on. Only from a client of the same tmux server and session: another server's panes of the same
    /// ids could show a different picture under the same number. Every way it takes none is logged.
    func takeKittyImages(into created: ghostty_tmux_client_t) {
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

    enum KittyDonorHold {
        case none
        case held
        case alreadyHeld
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

    /// The tmux server and session the client before this one attached to, back past reconnects replaced before
    /// they attached: a reattach finds the session by it when its name is gone. Nil for a first attach. For a session
    /// the launch script created, it is what tmux named when asked after the attach.
    func lastAttachedServer() -> TmuxServerIdentity? {
        var source = kittyDonorLock.withLock { kittyPredecessor }
        while let predecessor = source {
            let (attached, server) = predecessor.queue.sync {
                (predecessor.madeClient, predecessor.attachedServer ?? predecessor.queriedServer)
            }
            if attached { return server }
            source = predecessor.kittyDonorLock.withLock { predecessor.kittyPredecessor }
        }
        return nil
    }

    /// Keeps what tmux named when asked after the attach (`TmuxServerIdentity.queryCommand`), for a successor's
    /// fallback. The kitty carry still goes by `attachedServer`, what the launch script printed.
    func learnQueriedServer(_ server: TmuxServerIdentity) {
        queue.async { [self] in queriedServer = server }
    }

    /// A successor may take this controller's uploads: its client stays past `shutdown` until the successor lets go.
    func claimKittyDonor() {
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

    func releaseKittyPredecessor() {
        let predecessor = kittyDonorLock.withLock { () -> TmuxSessionController? in
            defer { kittyPredecessor = nil }
            return kittyPredecessor
        }
        predecessor?.releaseKittyDonorClaim()
    }

    /// Keeps the uploads the panes' output finished on the phone, and forgets the ones their programs deleted.
    func keepKittyUploads(_ events: [TmuxKittyUploadScanner.Event]) {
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
    func failPendingKittyRestores() {
        preconditionOnWriterQueue()
        let restores = pendingKittyRestores
        pendingKittyRestores.removeAll()
        restores.forEach { $0.fail() }
    }

    /// Feeds the kept uploads waiting for a line's start outside a reply, if the stream is at one. A pane whose own
    /// upload is still arriving keeps its restores until that upload is through: fed in between its chunks, either
    /// picture would be lost.
    func feedPendingKittyRestores(to client: ghostty_tmux_client_t) -> ghostty_tmux_result_e {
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
}
