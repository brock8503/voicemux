import AudioToolbox
import Combine
import Foundation
import Observation

/// Runs `AgentCheckInPlan` against the agent's session: closes a quiet voice conversation into standby, and reopens
/// it at each check-in that has something to say, carrying the conversation on. The dock shows standby from here.
///
/// It follows the session's phase, activity and transcript: a user line is the user speaking, an agent line or a
/// change of activity the agent, a tool running or an approval up keeps the conversation from going quiet. Only a
/// voice conversation goes to standby. Stop, a conversation the user starts, or the app going to the background
/// ends standby. Logs say what it did and when, never what was said or the agent's reason.
@MainActor @Observable
final class AgentCheckInScheduler {
    /// Where the conversation is: the dock reads standby and the next check-in from it.
    private(set) var plan = AgentCheckInPlan()

    /// The words a check-in opens with, as `remux_opening`, until its conversation starts; nil otherwise.
    @ObservationIgnored private(set) var pendingOpening: String?
    /// A fingerprint of what's on screen (the focused pane's text): a check-in reopens the call when it changed.
    @ObservationIgnored var screenFingerprint: @MainActor () -> Int = { 0 }
    /// Settings' Check In After Silence.
    @ObservationIgnored var isEnabled: @MainActor () -> Bool = { true }
    /// Starts the check-in's voice conversation, carrying the quiet one on (`AgentAudioCoordinator.startVoice`):
    /// false when it didn't launch (the microphone refused, or cancelled by Stop while it waited).
    @ObservationIgnored var startVoice: @MainActor (AgentCarryOn) async -> Bool = { _ in false }
    /// Whether the user is dictating in a composer: a check-in then waits rather than take the microphone.
    @ObservationIgnored var isDictating: @MainActor () -> Bool = { false }
    /// Whether the user is on a phone call (`AgentPhoneCalls`): a check-in then waits for it to end.
    @ObservationIgnored var isOnPhoneCall: @MainActor () -> Bool = { false }
    @ObservationIgnored var chime: @MainActor () -> Void = { AudioServicesPlaySystemSound(1_057) }

    @ObservationIgnored private let session: AgentSession
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @MainActor (TimeInterval) async -> Void
    @ObservationIgnored private var observations: Set<AnyCancellable> = []
    /// Tells each call whether it can check back (`AgentCheckInToolHint`).
    @ObservationIgnored private var toolHint: AgentCheckInToolHint?
    /// Whether the agent is speaking now: standby waits for it to finish.
    @ObservationIgnored private var agentIsSpeaking = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// A check-in's voice start, which may wait on dictation finishing or the microphone prompt.
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// A due check-in held back while the user dictates, until then.
    @ObservationIgnored private var heldUntil: Date?
    @ObservationIgnored private var fingerprintAtQuiet: Int?
    @ObservationIgnored private var closingForStandby = false
    @ObservationIgnored private var openingCheckIn = false
    /// Whether a check-in's call is on its way and not live yet: ending it then is Stop, not an unanswered one.
    var isOpeningCheckIn: Bool { openingCheckIn }
    /// The check-in that gives up: its call ends for good once the agent has said so.
    @ObservationIgnored private var isFinalCall = false
    @ObservationIgnored private var seenTranscript: Set<String> = []
    @ObservationIgnored private var wasBusy = false

    /// How long a due check-in waits for dictation to finish before it looks again.
    static let dictationHold: TimeInterval = 15

    init(
        session: AgentSession,
        now: @escaping @MainActor () -> Date = Date.init,
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.session = session
        self.now = now
        self.sleep = sleep
        session.holdsDockAfterEnding = { [weak self] in self?.isStandingBy == true }
        session.checkInTools = [
            AgentCheckIn.scheduleName: { [weak self] in self?.schedule($0) ?? AgentCheckIn.unavailable },
            AgentCheckIn.cancelName: { [weak self] _ in self?.cancel() ?? AgentCheckIn.unavailable }
        ]
        // @Published sends before the value lands, so each handler is given the new value.
        session.$phase.sink { [weak self] in self?.phaseChanged($0) }.store(in: &observations)
        toolHint = AgentCheckInToolHint(session: session, isEnabled: { [weak self] in self?.isEnabled() ?? false })
        session.$activity.sink { [weak self] in self?.activityChanged($0) }.store(in: &observations)
        session.$transcript.sink { [weak self] in self?.transcriptChanged($0) }.store(in: &observations)
        // Settings' Check In After Silence turned off ends a standby or a plan under way now.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.plan.state != .off, !self.isEnabled() else { return }
                    VoiceMuxLog.info(.agent, "checkIn.turnedOff")
                    self.stop()
                }
            }
            .store(in: &observations)
    }

    var isStandingBy: Bool {
        if case .standby = plan.state { true } else { false }
    }

    /// The dock's line in standby: when the next check-in is, or the agent's reason for it.
    func standbyLine(at date: Date) -> String? {
        guard case .standby(_, let next, _, _, let reason) = plan.state else { return nil }
        if let reason { return "Standing by. Back about \(reason)" }
        let minutes = max(1, Int((next.timeIntervalSince(date) / 60).rounded(.up)))
        return "Standing by. Next check-in in \(minutes) min"
    }

    /// Stop, or the app going to the background: no more check-ins, and the dock goes.
    func stop() {
        let wasStandingBy = isStandingBy
        plan.stop()
        isFinalCall = false
        timer?.cancel()
        // A check-in's call still starting doesn't launch, nor does its opening go to the next conversation.
        starting?.cancel()
        starting = nil
        openingCheckIn = false
        pendingOpening = nil
        heldUntil = nil
        if wasStandingBy, session.phase != .live, session.phase != .connecting { session.presentation = .hidden }
    }

    /// The user starting voice themselves (Talk, the orb): standby's conversation carries on, and a check-in's call
    /// still starting (waiting on the microphone prompt) becomes theirs, an ordinary one without the check-in's words.
    func userStartsVoice() -> AgentCarryOn? {
        guard isStandingBy else { return nil }
        if openingCheckIn {
            VoiceMuxLog.info(.agent, "checkIn.takenByUser")
            openingCheckIn = false
            pendingOpening = nil
            isFinalCall = false
            // Its launch, still waiting on the same prompt, would dock the voice screen the user asked for.
            starting?.cancel()
            starting = nil
        }
        return AgentCheckIn.carryOn
    }

    /// The `remux_opening` for a conversation starting now: a check-in's words, once.
    func takeOpening() -> String? {
        defer { pendingOpening = nil }
        return pendingOpening
    }

    // MARK: Tools

    private func schedule(_ call: AgentToolCall) -> AgentToolReply {
        do {
            let request = try AgentCheckIn.request(from: call.arguments)
            guard isEnabled(), session.mode == .voice else {
                return AgentCheckIn.reply(["ok": .bool(false), "message": .string(AgentCheckIn.offMessage)])
            }
            plan.noteRequest(request)
            VoiceMuxLog.info(.agent, "checkIn.requested", ["after_s": Int(request.after)])
            rearm()
            return AgentCheckIn.reply(["ok": .bool(true), "due_in_seconds": .number(request.after)])
        } catch {
            VoiceMuxLog.error(.agent, "checkIn.badRequest", ["error": String(describing: type(of: error))])
            return .failure(message: error.localizedDescription, userRejected: false)
        }
    }

    private func cancel() -> AgentToolReply {
        let had = plan.cancelRequest()
        rearm()
        return AgentCheckIn.reply(["ok": .bool(true), "had_one": .bool(had)])
    }

    // MARK: Following the session

    private func phaseChanged(_ phase: AgentPhase) {
        switch phase {
        case .live where session.mode == .voice && isEnabled():
            heldUntil = nil
            plan.wentLive(at: now(), isCheckInCall: openingCheckIn)
            openingCheckIn = false
        case .live:
            plan.stop()
        case .ended where closingForStandby:
            closingForStandby = false
        case .ended(let reason) where reason == AgentCheckIn.agentHungUp && !isFinalCall
            && plan.agentHangUpGoesToStandby(at: now()):
            // The server's silence timeout hung up first: the same as our own standby.
            enterStandby(closing: false)
        case .ended(let reason) where reason == nil && openingCheckIn:
            // The user ended a check-in's call before it was live (the voice screen's End, VoiceOver's, the dock's
            // X): Stop, not a call nobody answered. A failed or dropped one has a reason or fails.
            VoiceMuxLog.info(.agent, "checkIn.endedByUser")
            stop()
        case .ended, .failed:
            if openingCheckIn {
                checkInCallDidNotOpen()
            } else {
                plan.stop()
                isFinalCall = false
            }
        case .connecting:
            // A new conversation: an end still owed to an earlier standby isn't this one's.
            closingForStandby = false
        case .idle:
            break
        }
        rearm()
    }

    private func activityChanged(_ activity: AgentActivity) {
        // The sink runs before `session.activity` changes, so the new value is kept here for `rearm`.
        agentIsSpeaking = activity == .speaking
        plan.noteAgent(activity, at: now())
        rearm()
    }

    private func transcriptChanged(_ transcript: [AgentTranscriptItem]) {
        let moment = now()
        var busy = false
        for item in transcript {
            switch item {
            // A carried-on conversation's lines take `earlier-` ids (`AgentSession.carryOverTranscript`): not new.
            case .user(let id, _) where !id.hasPrefix("earlier-") && seenTranscript.insert(id).inserted:
                plan.noteActivity(at: moment, byUser: true)
                // The user speaking interrupts the agent: it isn't speaking, whatever its last activity said.
                agentIsSpeaking = false
                // An answer to the last check-in makes an ordinary conversation, which goes to standby again.
                isFinalCall = false
            case .agent(let id, _, _) where !id.hasPrefix("earlier-") && seenTranscript.insert(id).inserted:
                plan.noteActivity(at: moment, byUser: false)
            case .tool(let record):
                if record.status == .running || record.status == .awaitingApproval { busy = true }
            default:
                break
            }
        }
        if transcript.isEmpty { seenTranscript = [] }
        if busy != wasBusy {
            wasBusy = busy
            plan.noteBusy(busy, at: moment)
        }
        rearm()
    }

    // MARK: The clock

    private func rearm() {
        timer?.cancel()
        let due: Date? = switch plan.state {
        // Never while the agent is speaking: going back to listening arms it again, at once if the quiet is due.
        case .live: agentIsSpeaking ? nil : plan.standbyDue
        case .standby(_, let next, _, _, _): next
        case .off: nil
        }
        guard let due else { return }
        let wait = max(0, max(due, heldUntil ?? due).timeIntervalSince(now()))
        timer = Task { [weak self, sleep] in
            await sleep(wait)
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }

    private func tick() {
        // Settings' Check In After Silence turned off since: nothing more, not even this one.
        guard isEnabled() else { return stop() }
        let moment = now()
        heldUntil = nil
        if let due = plan.standbyDue, moment >= due {
            if isFinalCall {
                isFinalCall = false
                plan.stop()
                Task { [session] in await session.end(reason: AgentCheckIn.stoppedLine) }
            } else {
                enterStandby(closing: true)
            }
        } else if case .standby(_, let next, _, _, _) = plan.state, moment >= next, isHeldBack {
            // The user is dictating, on the phone, or starting their own call: the check-in waits rather than take
            // the microphone or the call from them. A call that goes live ends standby; the check-in comes after it.
            // Held as long as its own wait, it passes quietly, so a hold with no end can't hold standby past 2 h.
            switch plan.passHeld(at: moment) {
            case .passQuietly(let number):
                VoiceMuxLog.info(.agent, "checkIn.passedHeld", ["number": number, "why": heldBackReason])
            case .giveUp(let number):
                VoiceMuxLog.info(.agent, "checkIn.giveUp", ["number": number, "held": true])
                return endWithoutCall()
            default:
                heldUntil = moment + Self.dictationHold
            }
        } else if let checkIn = plan.checkInDue(at: moment, changed: screenFingerprint() != fingerprintAtQuiet) {
            run(checkIn)
        }
        rearm()
    }

    private var isHeldBack: Bool { isDictating() || isOnPhoneCall() || isUsersCall }

    /// A call is connecting that a check-in didn't open: the user's own.
    private var isUsersCall: Bool { session.phase == .connecting && !openingCheckIn }

    private func enterStandby(closing: Bool) {
        plan.enterStandby(at: now())
        fingerprintAtQuiet = screenFingerprint()
        VoiceMuxLog.info(.agent, "checkIn.standby", ["closing": closing])
        guard closing else { return }
        closingForStandby = true
        // Standby lives on the dock: a full-screen or open conversation goes back to it.
        if session.presentation != .hidden { session.presentation = .docked }
        Task { [session] in await session.end() }
    }

    private func run(_ checkIn: AgentCheckInPlan.CheckIn) {
        switch checkIn {
        case .passQuietly(let number):
            VoiceMuxLog.info(.agent, "checkIn.passed", ["number": number])
        case .reopen(let number, let reason):
            VoiceMuxLog.info(.agent, "checkIn.reopen", ["number": number, "asked": reason != nil])
            reopen(opening: AgentCheckIn.opening(reason: reason))
        case .giveUp(let number):
            VoiceMuxLog.info(.agent, "checkIn.giveUp", ["number": number])
            isFinalCall = true
            reopen(opening: AgentCheckIn.givingUpOpening)
        }
    }

    private func reopen(opening: String) {
        pendingOpening = opening
        openingCheckIn = true
        fingerprintAtQuiet = screenFingerprint()
        chime()
        starting?.cancel()
        starting = Task { [weak self, startVoice] in
            let started = await startVoice(AgentCheckIn.carryOn)
            // A launch that failed went through `phaseChanged`; one that never launched comes back here.
            guard !started, !Task.isCancelled, let self, self.openingCheckIn else { return }
            VoiceMuxLog.error(.agent, "checkIn.startFailed")
            self.checkInCallDidNotOpen()
            self.rearm()
        }
    }
}

extension AgentCheckInScheduler {
    /// The check-in's call didn't open: as one nobody answered, back to standby, or done if it was the last.
    fileprivate func checkInCallDidNotOpen() {
        openingCheckIn = false
        pendingOpening = nil
        plan.wentLive(at: now(), isCheckInCall: true)
        if isFinalCall { endWithoutCall() } else { enterStandby(closing: false) }
    }

    /// Standby gave up with no call to say so (held back, or its call didn't open): checking in ends, and the
    /// dock, which standby held, goes once its line has had its while. `stop` alone left it up for good, as the
    /// plan was already off.
    fileprivate func endWithoutCall() {
        stop()
        session.hideAfterEnding()
    }

    /// What holds a due check-in back, for the log.
    fileprivate var heldBackReason: String {
        isDictating() ? "dictation" : isOnPhoneCall() ? "phoneCall" : "usersCall"
    }
}
