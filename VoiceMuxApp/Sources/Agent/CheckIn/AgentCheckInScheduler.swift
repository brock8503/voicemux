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
    /// Starts the check-in's voice conversation, carrying the quiet one on (`AgentAudioCoordinator.startVoice`).
    @ObservationIgnored var startVoice: @MainActor (AgentCarryOn) async -> Void = { _ in }
    @ObservationIgnored var chime: @MainActor () -> Void = { AudioServicesPlaySystemSound(1_057) }

    @ObservationIgnored private let session: AgentSession
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @MainActor (TimeInterval) async -> Void
    @ObservationIgnored private var observations: Set<AnyCancellable> = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var fingerprintAtQuiet: Int?
    @ObservationIgnored private var closingForStandby = false
    @ObservationIgnored private var openingCheckIn = false
    /// The check-in that gives up: its call ends for good once the agent has said so.
    @ObservationIgnored private var isFinalCall = false
    @ObservationIgnored private var seenTranscript: Set<String> = []
    @ObservationIgnored private var wasBusy = false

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
        session.$activity.sink { [weak self] in self?.activityChanged($0) }.store(in: &observations)
        session.$transcript.sink { [weak self] in self?.transcriptChanged($0) }.store(in: &observations)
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
        if wasStandingBy, session.phase != .live, session.phase != .connecting { session.presentation = .hidden }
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
            plan.wentLive(at: now(), isCheckInCall: openingCheckIn)
            openingCheckIn = false
        case .live:
            plan.stop()
        case .ended where closingForStandby:
            closingForStandby = false
        case .ended(let reason) where reason == AgentCheckIn.agentHungUp && plan.standbyDue != nil && !isFinalCall:
            // The server's silence timeout hung up first: the same as our own standby.
            enterStandby(closing: false)
        case .ended, .failed:
            if openingCheckIn {
                // The check-in's call didn't open: as one nobody answered, back to standby, or done if it was the last.
                openingCheckIn = false
                plan.wentLive(at: now(), isCheckInCall: true)
                if isFinalCall { stop() } else { enterStandby(closing: false) }
            } else {
                plan.stop()
                isFinalCall = false
            }
        case .idle, .connecting:
            break
        }
        rearm()
    }

    private func activityChanged(_ activity: AgentActivity) {
        guard activity != .listening else { return }
        plan.noteActivity(at: now(), byUser: false)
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
        case .live: plan.standbyDue
        case .standby(_, let next, _, _, _): next
        case .off: nil
        }
        guard let due else { return }
        let wait = max(0, due.timeIntervalSince(now()))
        timer = Task { [weak self, sleep] in
            await sleep(wait)
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }

    private func tick() {
        let moment = now()
        if let due = plan.standbyDue, moment >= due {
            if isFinalCall {
                isFinalCall = false
                plan.stop()
                Task { [session] in await session.end(reason: AgentCheckIn.stoppedLine) }
            } else {
                enterStandby(closing: true)
            }
        } else if let checkIn = plan.checkInDue(at: moment, changed: screenFingerprint() != fingerprintAtQuiet) {
            run(checkIn)
        }
        rearm()
    }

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
        Task { await startVoice(AgentCheckIn.carryOn) }
    }
}
