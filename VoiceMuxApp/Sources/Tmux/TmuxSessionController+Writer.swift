import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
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
    /// The recapture takes the pane's screens first and keeps its own history, so the switch shows after one round
    /// trip; tmux's history follows without holding the pane, as long as it joins the pane's own cleanly.
    func submitPaneSelectionOnWriter(
        _ paneID: TmuxPaneID,
        in window: WindowInfo,
        request: Request,
        drainOutbound: Bool
    ) {
        guard admitCommandOnWriter(command: Self.selectPaneCommand(paneID), request: request) else { return }
        if window.zoomed, let client {
            let result = ghostty_tmux_client_refresh_pane_screen_first(client, paneID.rawValue)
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

    func enqueueOnWriter(command: String, request: Request) {
        submitCommandOnWriter(command: command, request: request, drainOutbound: true)
    }

    func submitCommandOnWriter(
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
    func admitClientSizeOnWriter(_ size: ClientSize) -> Bool {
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

    func submitPaneQueryOnWriter(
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

    func submitCommandOnWriter(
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

    func enqueueCommandTokenOnWriter(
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

    func submitCommandGroupOnWriter(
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
    func admitZoomGroup(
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
    func zoomAfterSentLines(of window: WindowInfo) -> Bool {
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
}
