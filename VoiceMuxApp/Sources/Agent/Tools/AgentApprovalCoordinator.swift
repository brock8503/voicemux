import Combine
import Foundation

/// Answers the router's approval requests for the user and reports each answer to the agent.
///
/// `approve` runs the stored request through `VoiceMuxToolRouter`, which applies its pinned pane, window,
/// session and time budget, then resolves the call's tool record in `AgentSession` with the reply. `deny`
/// dequeues it through the router and tells the agent the user denied it. Either one acts once: the
/// request leaves the queue before anything runs, so a second tap finds nothing.
///
/// A request still waiting `expiry` after it reached the router is marked `expired`, dequeued, and failed
/// with "The approval timed out.", so the agent hears back before ElevenLabs stops waiting at 120 seconds.
///
/// When the conversation ends or fails, or a new one starts connecting, every waiting request is cancelled
/// (`cancelled`): nothing runs and nothing is sent, and the tool records are failed locally. A call that
/// lands in the queue after the end, because the router was still deciding, is swept the same way. The
/// router's `typeFreely` goes back to `typeFreelyDefault` when a conversation ends and whenever a new one
/// starts, a mode switch that goes straight to connecting included; `setTypeFreelyDefault` changes it, for the
/// conversation on as well. The coordinator points the router's
/// `currentConversation` at the session while it is connecting or live (`VoiceMuxToolRouter.noConversation`
/// otherwise), so the router stamps each request with its conversation and refuses one that would be queued
/// or run after it; a request stamped with an earlier conversation that still reaches the queue is cancelled.
///
/// `approve` and `deny` take the request the card showed (`Expected`) and act only while that exact request
/// is the one waiting, so a call id the agent reused can't be answered by a tap on the old copy.
///
/// MCP requests (`isMCP`), which the session queues here through `AgentSession.mcpApprovalHandler`, never reach
/// the router, which knows no host tool: approving, denying or expiring one dequeues it and answers the agent
/// with `AgentSession.answerMCPApproval` (expiry as not approved). The host server runs the call, so nothing
/// runs in the app and nothing is outlined in the terminal.
@MainActor final class AgentApprovalCoordinator: ObservableObject {
    /// A request as a card showed it: what an answer is for.
    struct Expected: Equatable {
        let id: String
        let conversation: Int
        let call: AgentToolCall
        let detail: String

        init(id: String, conversation: Int, call: AgentToolCall, detail: String) {
            self.id = id
            self.conversation = conversation
            self.call = call
            self.detail = detail
        }

        init(_ request: AgentApprovalRequest) {
            self.init(id: request.id, conversation: request.conversation, call: request.call, detail: request.detail)
        }

        func matches(_ request: AgentApprovalRequest) -> Bool {
            request.id == id && request.conversation == conversation && request.call == call && request.detail == detail
        }
    }

    /// A call id within the conversation it was asked in.
    struct Mark: Hashable {
        let conversation: Int
        let id: String
    }

    /// How long a request may wait for the user. Under the 120 seconds the agent waits for the reply.
    static let expiry: Duration = .seconds(110)
    static let deniedMessage = "The user denied this action."
    static let timedOutMessage = "The approval timed out."
    static let cancelledReason = "The conversation ended."

    /// Requests that timed out. A new request queued under the same id clears its mark.
    @Published private(set) var expired: Set<Mark> = []
    /// Requests cancelled because their conversation ended. A new request queued under the same id clears its mark.
    @Published private(set) var cancelled: Set<Mark> = []
    /// Approved requests whose call is running now, out of the queue but not yet answered.
    @Published private(set) var running: Set<Mark> = []
    /// The request the user is asked about first: the oldest waiting request of the current conversation whose
    /// tool record awaits approval. The terminal highlights its target and the dock's "Tap to review" goes to it.
    @Published private(set) var reviewRequest: AgentApprovalRequest?

    /// What the request under review acts on, for the terminal to highlight.
    var highlightTarget: AgentApprovalTarget? { reviewRequest?.target }

    /// What the dock shows of the queue: the request under review and the approved calls running now.
    var dockApprovals: AgentDockSummary.Approvals {
        let current = session.conversation
        return AgentDockSummary.Approvals(
            reviewTargetID: reviewRequest?.id,
            running: Set(running.filter { $0.conversation == current }.map(\.id))
        )
    }

    func isExpired(_ id: String, in conversation: Int) -> Bool {
        expired.contains(Mark(conversation: conversation, id: id))
    }

    func isCancelled(_ id: String, in conversation: Int) -> Bool {
        cancelled.contains(Mark(conversation: conversation, id: id))
    }

    func isRunning(_ id: String, in conversation: Int) -> Bool {
        running.contains(Mark(conversation: conversation, id: id))
    }

    private let center: AgentApprovalCenter
    private let router: VoiceMuxToolRouter
    private let session: AgentSession
    /// What the router's `typeFreely` starts each conversation at: Settings' "Let the agent type freely".
    private(set) var typeFreelyDefault: Bool
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    /// Whether the conversation the queue belongs to is over, as of the latest phase.
    private var isOver: Bool
    /// The conversation the queue belongs to.
    private var conversation: Int
    private var expiryTasks: [String: Task<Void, Never>] = [:]
    private var sweepScheduled = false
    private var observations: [AnyCancellable] = []

    convenience init(center: AgentApprovalCenter, router: VoiceMuxToolRouter, session: AgentSession, typeFreelyDefault: Bool = false) {
        self.init(center: center, router: router, session: session, clock: ContinuousClock(), typeFreelyDefault: typeFreelyDefault)
    }

    /// `clock` times expiry against each request's `enqueuedAt`, so it must tell `ContinuousClock` time.
    init<C: Clock>(
        center: AgentApprovalCenter,
        router: VoiceMuxToolRouter,
        session: AgentSession,
        clock: C,
        typeFreelyDefault: Bool = false
    ) where C.Instant == ContinuousClock.Instant {
        self.center = center
        self.router = router
        self.session = session
        self.typeFreelyDefault = typeFreelyDefault
        self.sleepUntil = { try await clock.sleep(until: $0, tolerance: nil) }
        self.isOver = !Self.isActive(session.phase)
        self.conversation = session.conversation
        // The router stamps each request with the conversation it came from and refuses stale ones.
        // Once the conversation has ended or failed, even before `end` counts a new one, nothing is current.
        session.mcpApprovalHandler = { [weak center] in center?.enqueue($0) }
        router.currentConversation = { [weak session] in
            guard let session, Self.isActive(session.phase) else { return VoiceMuxToolRouter.noConversation }
            return session.conversation
        }
        // `@Published` announces a value before it lands; each handler works from the announced value. The
        // phase isn't deduplicated: a launch from `.connecting` announces `.connecting` again for a new conversation.
        observations = [
            center.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
            center.$pending.sink { [weak self] in self?.pendingChanged($0) },
            session.$phase.dropFirst().sink { [weak self] in self?.phaseChanged($0) },
            session.$transcript.sink { [weak self] transcript in
                self?.updateReview(transcript: transcript)
                self?.scheduleSweep()
            },
        ]
    }

    /// Runs `expected` and sends its result to the agent. Does nothing unless it is the request waiting under its id.
    func approve(_ expected: Expected) async {
        await answer(expected, approved: true)
    }

    /// Tells the agent the user denied `expected`. Does nothing unless it is the request waiting under its id.
    func deny(_ expected: Expected) async {
        await answer(expected, approved: false)
    }

    // MARK: Answers

    private func answer(_ expected: Expected, approved: Bool) async {
        let id = expected.id
        guard !isOver, expected.conversation == conversation,
              let waiting = center.pending.first(where: { $0.id == id }), expected.matches(waiting)
        else { return }
        stopExpiry(id)
        let asked = conversation
        if waiting.isMCP {
            guard center.resolve(id: id, approved: approved) != nil else { return }
            await answerHostServer(waiting, approved: approved, in: asked)
            return
        }
        let mark = Mark(conversation: waiting.conversation, id: id)
        if approved { running.insert(mark) }
        defer { if approved { running.remove(mark) } }
        guard let reply = await router.resolveApproval(id: id, approved: approved) else { return }
        await deliver(id, approved ? reply : .failure(message: Self.deniedMessage, userRejected: true), in: asked)
    }

    private func expire(_ id: String) async {
        expiryTasks[id] = nil
        guard !isOver, let waiting = center.pending.first(where: { $0.id == id }) else { return }
        let asked = conversation
        if waiting.isMCP {
            guard center.resolve(id: id, approved: false) != nil else { return }
            expired.insert(Mark(conversation: waiting.conversation, id: id))
            await answerHostServer(waiting, approved: false, in: asked)
            return
        }
        guard await router.resolveApproval(id: id, approved: false) != nil else { return }
        expired.insert(Mark(conversation: waiting.conversation, id: id))
        await deliver(id, .failure(message: Self.timedOutMessage, userRejected: false), in: asked)
    }

    /// Answers the MCP call of `request`, already dequeued, unless the conversation it was asked in is over, in
    /// which case its record is only failed locally.
    private func answerHostServer(_ request: AgentApprovalRequest, approved: Bool, in asked: Int) async {
        guard !isOver, conversation == asked else {
            session.abandonPendingTool(callID: request.id)
            return
        }
        await session.answerMCPApproval(callID: request.call.id, approved: approved)
    }

    /// Sends `reply` for `id` unless the conversation it was asked in is over, in which case the record is
    /// only failed locally.
    private func deliver(_ id: String, _ reply: AgentToolReply, in asked: Int) async {
        guard !isOver, conversation == asked else {
            session.abandonPendingTool(callID: id)
            return
        }
        await session.resolvePendingTool(callID: id, reply: reply)
    }

    // MARK: Conversation

    private static func isActive(_ phase: AgentPhase) -> Bool {
        switch phase {
        case .connecting, .live: return true
        case .idle, .ended, .failed: return false
        }
    }

    private func phaseChanged(_ phase: AgentPhase) {
        // A launch counts its conversation before it announces `.connecting`.
        let isNewConversation = session.conversation != conversation
        conversation = session.conversation
        // Typing freely lasts one conversation, even when a mode switch starts the next without an end.
        if isNewConversation { router.policy.typeFreely = typeFreelyDefault }
        defer { updateReview() }
        switch phase {
        case .live:
            isOver = false
        case .connecting:
            if isNewConversation {
                // Requests left from the previous conversation.
                sweep()
                expired = []
                cancelled = []
            }
            isOver = false
        case .idle, .ended, .failed:
            endConversation()
        }
    }

    /// Settings' switch changed: each conversation from now starts at `on`, and the one on, if any, follows.
    func setTypeFreelyDefault(_ on: Bool) {
        typeFreelyDefault = on
        router.policy.typeFreely = on
    }

    private func endConversation() {
        isOver = true
        router.policy.typeFreely = typeFreelyDefault
        sweep()
    }

    /// Cancels every waiting request and fails every record still awaiting approval, nothing sent.
    private func sweep() {
        let askedIn = Dictionary(center.pending.map { ($0.id, $0.conversation) }, uniquingKeysWith: { first, _ in first })
        for cancellation in router.cancelAllApprovals(reason: Self.cancelledReason) {
            stopExpiry(cancellation.callID)
            cancelled.insert(Mark(conversation: askedIn[cancellation.callID] ?? conversation, id: cancellation.callID))
            session.abandonPendingTool(callID: cancellation.callID)
        }
        for case .tool(let record) in session.transcript where record.status == .awaitingApproval {
            session.abandonPendingTool(callID: record.id)
        }
    }

    /// Cancels the waiting requests stamped with an earlier conversation than the current one.
    private func sweepStale() {
        for request in center.pending where request.conversation != session.conversation {
            guard center.resolve(id: request.id, approved: false) != nil else { continue }
            stopExpiry(request.id)
            cancelled.insert(Mark(conversation: request.conversation, id: request.id))
            session.abandonPendingTool(callID: request.id)
        }
    }

    // MARK: Review

    /// Recomputes `reviewRequest` from the announced queue or transcript, publishing only a change.
    private func updateReview(pending: [AgentApprovalRequest]? = nil, transcript: [AgentTranscriptItem]? = nil) {
        let pending = pending ?? center.pending
        let transcript = transcript ?? session.transcript
        var awaiting: Set<String> = []
        for case .tool(let record) in transcript where record.status == .awaitingApproval { awaiting.insert(record.id) }
        let current = session.conversation
        let next = pending.first { $0.conversation == current && awaiting.contains($0.id) }
        if next != reviewRequest { reviewRequest = next }
    }

    /// Sweeps once the change being announced has landed: everything while the conversation is over,
    /// else the requests left from an earlier conversation.
    private func scheduleSweep(stale: Bool = false) {
        guard isOver || stale, !sweepScheduled else { return }
        sweepScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.sweepScheduled = false
            if self.isOver { self.sweep() } else { self.sweepStale() }
        }
    }

    // MARK: Expiry

    private func pendingChanged(_ pending: [AgentApprovalRequest]) {
        updateReview(pending: pending)
        // A request newly queued under an id that timed out or was cancelled before is a new request.
        for request in pending {
            let mark = Mark(conversation: request.conversation, id: request.id)
            guard expired.contains(mark) || cancelled.contains(mark) else { continue }
            guard !center.pending.contains(where: { $0.id == request.id && $0.conversation == request.conversation }) else { continue }
            expired.remove(mark)
            cancelled.remove(mark)
        }
        guard !isOver else {
            if !pending.isEmpty { scheduleSweep() }
            return
        }
        let ids = Set(pending.map(\.id))
        for id in expiryTasks.keys where !ids.contains(id) { stopExpiry(id) }
        if pending.contains(where: { $0.conversation != session.conversation }) { scheduleSweep(stale: true) }
        for request in pending where expiryTasks[request.id] == nil && request.conversation == session.conversation {
            let id = request.id
            let deadline = request.enqueuedAt + Self.expiry
            let sleepUntil = self.sleepUntil
            expiryTasks[id] = Task { @MainActor [weak self] in
                do { try await sleepUntil(deadline) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.expire(id)
            }
        }
    }

    private func stopExpiry(_ id: String) {
        expiryTasks.removeValue(forKey: id)?.cancel()
    }
}
