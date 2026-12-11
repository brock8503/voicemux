import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    func publishState(_ next: SessionState) {
        preconditionOnWriterQueue()
        guard state != next else { return }
        publishPendingTopology()
        VoiceMuxLog.info(.tmux, "state", ["state": "\(next)", "from": "\(state)"])
        state = next
        DispatchQueue.main.async { self.callbacks.onState(next) }
    }

    func handleClientFailure(_ result: ghostty_tmux_result_e) {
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

    func reportImmediateFailure(_ result: ghostty_tmux_result_e, request: Request) {
        preconditionOnWriterQueue()
        guard result != GHOSTTY_TMUX_RESULT_OK else { return }
        reportRequestFailure(request)
        failClientIfUnusable(result)
    }

    func failClientIfUnusable(_ result: ghostty_tmux_result_e) {
        if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED || result == GHOSTTY_TMUX_RESULT_CLOSED {
            handleClientFailure(result)
        }
    }

    func reportRequestFailure(_ request: Request) {
        VoiceMuxLog.warning(.tmux, "request.failed", ["request": "\(request)", "state": "\(state)"])
        DispatchQueue.main.async { self.callbacks.onRequestFailed(request) }
    }

    func paneQueryResult(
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

    func outstandingPaneDirectoryQueries() -> [
        @Sendable (Result<String, PaneCurrentDirectoryError>) -> Void
    ] {
        requestsByToken.values.compactMap {
            guard case .paneCurrentDirectory(_, let completion) = $0 else { return nil }
            return completion
        }
    }

    func failOutstandingPaneDirectoryQueries(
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
    var isAttached: Bool {
        switch state {
        case .detached, .closed: return false
        case .attaching, .syncing, .ready: return true
        }
    }

    static func commandError(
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

    func commandReplyResult(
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

    func outstandingCommandReplies() -> [
        @Sendable (Result<String, TmuxCommandError>) -> Void
    ] {
        requestsByToken.values.compactMap {
            guard case .commandReply(let completion) = $0 else { return nil }
            return completion
        }
    }

    func failOutstandingCommandReplies(with error: TmuxCommandError = .sessionUnavailable) {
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
    static func losesConnection(_ reason: DetachReason) -> Bool {
        reason == .transportClosed || reason == .keepaliveTimeout || reason == .pathChanged
    }

    /// The connection to tmux was lost and nothing has shut this controller down since.
    var isConnectionLost: Bool {
        guard !shuttingDown, case .detached(let reason?) = state else { return false }
        return Self.losesConnection(reason)
    }

    func outstandingTrackedInputCompletions() -> [@Sendable (Bool) -> Void] {
        requestsByToken.values.compactMap {
            guard case .trackedInput(let completion) = $0 else { return nil }
            return completion
        }
    }

    func failOutstandingTrackedInput() {
        preconditionOnWriterQueue()
        roundTripStarts.removeAll()
        let completions = outstandingTrackedInputCompletions()
        requestsByToken = requestsByToken.filter {
            guard case .trackedInput = $0.value else { return true }
            return false
        }
        completions.forEach { $0(false) }
    }

    func preconditionOnWriterQueue() {
        dispatchPrecondition(condition: .onQueue(queue))
    }

    func activePaneID(in topology: TopologySnapshot?) -> TmuxPaneID? {
        guard let topology, let windowID = topology.activeWindowID else { return nil }
        return topology.windows.first(where: { $0.id == windowID })?.activePaneID
    }
}
