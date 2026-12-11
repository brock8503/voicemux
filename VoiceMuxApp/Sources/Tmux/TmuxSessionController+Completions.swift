import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    func handleCommandCompletion(_ completion: ghostty_tmux_command_completion_s) {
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

    func admitZoomMarksQuery() {
        preconditionOnWriterQueue()
        guard zoomOwner != nil, let client, outboundSink != nil, !shuttingDown else { return }
        let (result, token) = enqueueCommandTokenOnWriter(TmuxZoomOwner.marksQuery, client: client)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            failClientIfUnusable(result)
            return
        }
        requestsByToken[token] = .zoomMarks
    }
}
