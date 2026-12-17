import Foundation

/// When a quiet voice conversation goes to standby, and when it comes back on: the rules alone, with the time passed
/// in, so they're tested without waiting. `AgentCheckInScheduler` runs them against the session and a clock.
///
/// Standby closes the call, so a long silence costs nothing; the agent is still there, on the dock, and checks in on
/// a backoff: 2 min, doubling, at most 30 min apart, until 2 h of quiet in all, when it says it's stopping. A check-in
/// with nothing new on screen passes without a call. The agent can ask for its first check-in itself
/// (`schedule_check_in`), for when a build or another agent should be done.
struct AgentCheckInPlan {
    /// How long a live voice conversation stays quiet before it goes to standby. Quiet counts from the user's last
    /// word, the agent's answer to it, or the end of a tool or approval: the agent's own "still there?" prompts
    /// (ElevenLabs' turn timeout, which may repeat every 30 s or so) don't restart it, or standby would never come.
    static let quietForStandby: TimeInterval = 45
    /// How long after its last word the agent goes to standby once it has asked to come back on.
    static let afterRequest: TimeInterval = 3
    /// How long a call a check-in opened waits for the user before going back to standby.
    static let unansweredCheckIn: TimeInterval = 20
    /// How long a conversation must have been quiet for the agent's hang-up to be the server's silence timeout
    /// (after ~45 s of quiet) rather than the agent ending the call (`end_call`, a few seconds after its last word).
    static let silenceHangUpQuiet: TimeInterval = 10
    static let firstCheckIn: TimeInterval = 120
    static let factor: Double = 2
    static let longestWait: TimeInterval = 30 * 60
    /// Quiet in all, from standby, after which the agent stops checking in.
    static let giveUpAfter: TimeInterval = 2 * 60 * 60
    /// The waits the agent may ask for (`schedule_check_in`'s `after_seconds`).
    static let requestableWaits: ClosedRange<Int> = 30...3600

    /// A check-in the agent asked for: when, from asking, and why, in its words.
    struct Request: Equatable {
        let after: TimeInterval
        let reason: String
    }

    /// What a check-in that falls due does.
    enum CheckIn: Equatable {
        /// Opens a call: something changed, or the agent asked for this one.
        case reopen(number: Int, reason: String?)
        /// Nothing new on screen and nobody asked: no call, and the next one is scheduled.
        case passQuietly(number: Int)
        /// The last one: opens a call to say it's stopping, and standby ends after it.
        case giveUp(number: Int)
    }

    enum State: Equatable {
        case off
        /// In a live conversation. `quietSince` is the last sound or action; nil while something is under way (a
        /// tool running, an approval up) that keeps the conversation from going quiet. `isCheckInCall` until the
        /// user answers a call a check-in opened.
        case live(quietSince: Date?, isCheckInCall: Bool)
        /// The call is closed. `standbySince` is when the quiet began, for the 2 h; `wait` the last wait, for the
        /// backoff; `number` the check-ins so far.
        case standby(standbySince: Date, next: Date, wait: TimeInterval, number: Int, reason: String?)
    }

    private(set) var state: State = .off
    /// The check-in the agent asked for in this conversation, taken when it goes to standby.
    private(set) var request: Request?
    /// Whether the agent has the turn: it is answering the user, a tool's result, or opening the call. Its lines
    /// and activity count as sound only then; once it goes back to listening, more from it is a prompt for the
    /// user, and the quiet goes on.
    private(set) var agentHasTheTurn = false
    /// The last sound in the live conversation, a prompt included: the agent hanging up soon after it is its own
    /// end_call, not the server's silence timeout.
    private var lastSound: Date?

    // MARK: Live

    /// A voice conversation went live, as the user started it or as a check-in reopened it.
    mutating func wentLive(at now: Date, isCheckInCall: Bool = false) {
        // A check-in's call opens with the agent saying why: that is its turn. On the user's own call the quiet
        // counts from going live, whatever the agent's greeting.
        agentHasTheTurn = isCheckInCall
        lastSound = nil
        switch state {
        case .standby(let since, _, let wait, let number, _) where isCheckInCall:
            state = .live(quietSince: now, isCheckInCall: true)
            resumeAfterCheckIn = Resumed(since: since, wait: wait, number: number)
        default:
            // The give-up check-in's call: 20 s for an answer too, with no backoff to go back to.
            state = .live(quietSince: now, isCheckInCall: isCheckInCall)
            resumeAfterCheckIn = nil
        }
    }

    /// Someone spoke, or the agent acted. The user speaking gives the agent the turn to answer; the agent counts
    /// only while it has the turn. The user answering a check-in's call makes it an ordinary conversation, and the
    /// backoff starts over.
    mutating func noteActivity(at now: Date, byUser: Bool) {
        guard case .live(let quietSince, let isCheckInCall) = state else { return }
        lastSound = now
        if byUser { agentHasTheTurn = true }
        guard byUser || agentHasTheTurn else { return }
        let answered = isCheckInCall && byUser
        if answered { resumeAfterCheckIn = nil }
        state = .live(quietSince: quietSince == nil ? nil : now, isCheckInCall: isCheckInCall && !answered)
    }

    /// The agent's activity changed at `now`: thinking or speaking is activity, listening the end of its turn.
    mutating func noteAgent(_ activity: AgentActivity, at now: Date) {
        if activity == .listening {
            noteAgentListening(at: now)
        } else {
            noteActivity(at: now, byUser: false)
        }
    }

    /// The agent went back to listening at `now`: the end of its turn starts the quiet, and anything more it says
    /// before the user speaks is a prompt that doesn't restart it.
    mutating func noteAgentListening(at now: Date) {
        guard agentHasTheTurn, case .live(let quietSince, let isCheckInCall) = state else { return }
        agentHasTheTurn = false
        state = .live(quietSince: quietSince == nil ? nil : now, isCheckInCall: isCheckInCall)
    }

    /// Something that keeps the conversation from going quiet began (true) or ended (false) at `now`. A tool's
    /// end gives the agent the turn, to say what came of it.
    mutating func noteBusy(_ busy: Bool, at now: Date) {
        guard case .live(_, let isCheckInCall) = state else { return }
        if !busy { agentHasTheTurn = true }
        state = .live(quietSince: busy ? nil : now, isCheckInCall: isCheckInCall)
    }

    /// The agent asked to come back on (`schedule_check_in`); a second ask replaces the first.
    mutating func noteRequest(_ request: Request) {
        self.request = request
        // It asked mid-turn, and says so before it stops: its words are its turn.
        agentHasTheTurn = true
    }

    mutating func cancelRequest() -> Bool {
        defer { request = nil }
        return request != nil
    }

    /// Whether the agent hanging up at `now` goes to standby: after 10 s or more of quiet it's the silence timeout,
    /// which standby stands for. Sooner, the agent ended the call itself and check-ins stop, as for the user's X;
    /// but a check-in's call, or one the agent asked to come back from, goes back to standby however soon.
    func agentHangUpGoesToStandby(at now: Date) -> Bool {
        guard case .live(let quietSince, let isCheckInCall) = state else { return false }
        if isCheckInCall || request != nil { return true }
        guard let quietSince else { return false }
        return now.timeIntervalSince(max(quietSince, lastSound ?? quietSince)) >= Self.silenceHangUpQuiet
    }

    /// When the live conversation goes to standby if nothing more happens; nil while something is under way.
    var standbyDue: Date? {
        guard case .live(let quietSince?, let isCheckInCall) = state else { return nil }
        if request != nil { return quietSince + Self.afterRequest }
        return quietSince + (isCheckInCall ? Self.unansweredCheckIn : Self.quietForStandby)
    }

    // MARK: Standby

    /// The call closed for quiet at `now`. A call a check-in opened that went unanswered carries on the backoff it
    /// came from, unless the agent asked on it for a wait of its own; any other starts one, at the agent's asked-for
    /// wait if it asked.
    mutating func enterStandby(at now: Date) {
        if let resumed = resumeAfterCheckIn {
            resumeAfterCheckIn = nil
            if let asked = request {
                // Its ask, with its reason, but still within the 2 h from the first quiet.
                request = nil
                schedule(
                    after: asked.after, since: resumed.since, number: resumed.number, reason: asked.reason, now: now
                )
                return
            }
            let wait = Self.nextWait(after: resumed.wait)
            schedule(after: wait, since: resumed.since, number: resumed.number, reason: nil, now: now)
            return
        }
        let asked = request
        request = nil
        schedule(after: asked?.after ?? Self.firstCheckIn, since: now, number: 0, reason: asked?.reason, now: now)
    }

    /// What the check-in due now does; `changed` is whether anything on screen changed since the quiet began.
    /// After a quiet pass the next one is scheduled; after the others the caller reopens the call, or ends standby.
    mutating func checkInDue(at now: Date, changed: Bool) -> CheckIn? {
        guard case .standby(let since, let next, let wait, let number, let reason) = state, now >= next else {
            return nil
        }
        let thisOne = number + 1
        if now.timeIntervalSince(since) >= Self.giveUpAfter - 1 {
            state = .off
            return .giveUp(number: thisOne)
        }
        // The agent's reason goes with the first check-in only; after it, only a change reopens the call.
        if reason == nil && !changed {
            schedule(after: Self.nextWait(after: wait), since: since, number: thisOne, reason: nil, now: now)
            return .passQuietly(number: thisOne)
        }
        // Nothing more falls due while the call opens; it goes live (`wentLive`) or fails back to standby.
        state = .standby(standbySince: since, next: .distantFuture, wait: wait, number: thisOne, reason: nil)
        return .reopen(number: thisOne, reason: reason)
    }

    /// A check-in held back (the user dictating, or on a phone call) for as long as its own wait: passed quietly,
    /// with the next at the doubled wait and the agent's reason kept for it, or the give-up once 2 h are up. Nil
    /// until then, so a short hold still ends in the check-in itself.
    mutating func passHeld(at now: Date) -> CheckIn? {
        guard case .standby(let since, let next, let wait, let number, let reason) = state, now >= next else {
            return nil
        }
        let thisOne = number + 1
        // The give-up first: the last check-in's `next` is clamped to the 2 h, its `wait` isn't.
        if now.timeIntervalSince(since) >= Self.giveUpAfter - 1 {
            state = .off
            return .giveUp(number: thisOne)
        }
        guard now >= next + wait else { return nil }
        schedule(after: Self.nextWait(after: wait), since: since, number: thisOne, reason: reason, now: now)
        return .passQuietly(number: thisOne)
    }

    /// The user tapped Stop, started a conversation, or the app went to the background.
    mutating func stop() {
        state = .off
        request = nil
        resumeAfterCheckIn = nil
        agentHasTheTurn = false
        lastSound = nil
    }

    /// The wait after `wait`: doubled, at most `longestWait`.
    static func nextWait(after wait: TimeInterval) -> TimeInterval {
        min(wait * factor, longestWait)
    }

    // MARK: Private

    /// The standby a check-in's call came from, until the user answers it or it goes back to standby.
    private var resumeAfterCheckIn: Resumed?

    private struct Resumed {
        let since: Date
        let wait: TimeInterval
        let number: Int
    }

    private mutating func schedule(after wait: TimeInterval, since: Date, number: Int, reason: String?, now: Date) {
        // The last check-in lands on the 2 h, not past it.
        let left = Self.giveUpAfter - now.timeIntervalSince(since)
        let clamped = max(0, min(wait, left))
        state = .standby(standbySince: since, next: now + clamped, wait: wait, number: number, reason: reason)
    }
}
