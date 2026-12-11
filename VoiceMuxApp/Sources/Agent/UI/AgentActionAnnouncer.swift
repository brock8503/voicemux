import Combine
import Foundation
import UIKit

/// Tells VoiceOver what the agent did, as each tool call it ran ends: "Agent ran git status in window 2".
///
/// At most one announcement every `interval`: what ends meanwhile is said together once it has passed, as
/// "Agent did 4 things. Open the conversation to see them." when it is more than one. Nothing is said while
/// VoiceOver is off, nor later of what ended then. A call waiting for approval isn't an action until it runs
/// (the approval card announces the request), so it is said only once it has run.
@MainActor final class AgentActionAnnouncer {
    static let interval: Duration = .seconds(2)

    private let post: (String) -> Void
    private let clock: any Clock<Duration>
    private let isVoiceOverRunning: () -> Bool
    /// The runs already seen ending (or ended when the announcer started), so each is said once.
    private var ended: Set<Run> = []
    /// What ended since the last announcement, oldest first.
    private var pending: [AgentAction] = []
    /// The announcement on its way, or the wait after one; while set, what ends joins `pending`.
    private var flush: Task<Void, Never>?
    private var observation: AnyCancellable?

    /// One run of a call: a call id the agent reuses starts a new run.
    private struct Run: Hashable {
        let id: String
        let startedAt: ContinuousClock.Instant
    }

    init(
        tracker: AgentActivityTracker,
        post: @escaping (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) },
        clock: any Clock<Duration> = ContinuousClock(),
        isVoiceOverRunning: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning }
    ) {
        self.post = post
        self.clock = clock
        self.isVoiceOverRunning = isVoiceOverRunning
        ended = Set(tracker.actions.filter { $0.endedAt != nil }.map(Self.run))
        // `$actions` publishes before the value lands, so the new value is used rather than read back.
        observation = tracker.$actions.dropFirst().sink { [weak self] actions in self?.track(actions) }
    }

    deinit {
        MainActor.assumeIsolated { flush?.cancel() }
    }

    private static func run(_ action: AgentAction) -> Run {
        Run(id: action.id, startedAt: action.startedAt)
    }

    private func track(_ actions: [AgentAction]) {
        let finished = actions.filter { $0.endedAt != nil }
        let new = finished.filter { !ended.contains(Self.run($0)) }
        // Only runs the tracker still keeps can end again, so the rest are forgotten.
        ended = Set(finished.map(Self.run))
        guard !new.isEmpty, isVoiceOverRunning() else { return }
        pending.append(contentsOf: new)
        if flush == nil { scheduleFlush(after: nil) }
    }

    /// Says what is pending once `wait` has passed on the clock (at the next turn when nil, so actions ending
    /// together are said together), then holds the next announcement for `interval`.
    private func scheduleFlush(after wait: Duration?) {
        let sleep = wait.map { clock.sleeper(for: $0) }
        flush = Task { [weak self] in
            if let sleep {
                guard (try? await sleep()) != nil else { return }
            } else {
                await Task.yield()
            }
            guard let self, !Task.isCancelled else { return }
            self.announcePending()
        }
    }

    private func announcePending() {
        guard !pending.isEmpty else {
            flush = nil
            return
        }
        let actions = pending
        pending = []
        if isVoiceOverRunning() { post(Self.announcement(for: actions)) }
        scheduleFlush(after: Self.interval)
    }

    static func announcement(for actions: [AgentAction]) -> String {
        if actions.count == 1, let action = actions.first { return AgentActionPhrase.pastTense(action) }
        return "Agent did \(actions.count) things. Open the conversation to see them."
    }
}

/// What the agent did, said as VoiceOver announces it and named as the voice screen's ticker shows it.
enum AgentActionPhrase {
    /// "Agent <past-tense action> <target>", or "Agent couldn't <action> <target>" when it failed.
    static func pastTense(_ action: AgentAction) -> String {
        let parts = parts(of: action)
        let verb = action.outcome == .failed ? "couldn't \(parts.base)" : parts.past
        return ["Agent", verb, parts.object].compactMap { $0 }.joined(separator: " ")
    }

    /// A call in plain words, as its card is titled: "Read pane %4", "Close window 2:server". Before it runs, or
    /// for a tool the terminal shows nothing for, its name alone: "Read pane", "List servers".
    static func title(tool: String, action: AgentAction?) -> String {
        guard let action, knownTools.contains(tool) else { return words(tool) }
        let parts = parts(of: action)
        return capitalized(joined(parts.base, parts.object) ?? parts.base)
    }

    /// What a running call is doing, as the agent's bar says it: "Reading pane %4", or from the name alone,
    /// "Listing servers".
    static func progressive(tool: String, action: AgentAction?) -> String {
        guard let action, knownTools.contains(tool) else {
            var name = words(tool).lowercased().split(separator: " ").map(String.init)
            guard let first = name.first else { return tool }
            name[0] = presentParticiple(first)
            return capitalized(name.joined(separator: " "))
        }
        let parts = parts(of: action)
        let verb = parts.base.split(separator: " ").map(String.init)
        let doing = ([presentParticiple(verb[0])] + verb.dropFirst()).joined(separator: " ")
        return capitalized(joined(doing, parts.object) ?? doing)
    }

    /// The tools `parts(of:)` has words for.
    private static let knownTools: Set<String> = [
        "read_pane", "type_text", "send_keys", "run_command", "run_shortcut", "tmux", "split_pane", "zoom_pane",
        "focus_pane", "close_pane", "focus_window", "rename_window", "close_window", "new_window", "switch_session",
        "open_session", "kill_session",
    ]

    /// "read_pane" as words: "Read pane".
    private static func words(_ tool: String) -> String {
        capitalized(tool.replacingOccurrences(of: "_", with: " "))
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// "read" as "reading", "close" as "closing", "run" as "running".
    private static func presentParticiple(_ verb: String) -> String {
        if ["run", "split", "get", "set", "put", "stop"].contains(verb) { return verb + String(verb.last!) + "ing" }
        if verb.hasSuffix("e"), !verb.hasSuffix("ee") { return verb.dropLast() + "ing" }
        return verb + "ing"
    }

    /// The target the ticker names: the window as the tabs show it (`2:server`), else the pane (`%3`), else
    /// the session.
    static func target(_ target: AgentActionTarget) -> String {
        if let window = window(target) { return window }
        return target.pane ?? target.session
    }

    /// The window as the tabs name it, `2:server`, or its index or name alone. Nil when the screen didn't
    /// list it: the raw tmux id (`@9`) is never spoken.
    private static func window(_ target: AgentActionTarget) -> String? {
        guard target.window != nil else { return nil }
        let name = target.windowName.flatMap { $0.isEmpty ? nil : $0 }
        switch (target.windowIndex, name) {
        case (let index?, let name?): return "\(index):\(name)"
        case (let index?, nil): return "\(index)"
        case (nil, let name?): return name
        case (nil, nil): return nil
        }
    }

    /// Where a pane action happened, shortest first: "in window 2", else "in pane %3", else "in session logs".
    /// A window known only by its tmux id is skipped, never spoken.
    private static func place(_ target: AgentActionTarget, naming pane: Bool = true) -> String? {
        if let window = target.windowIndex.map(String.init) ?? window(target) { return "in window \(window)" }
        guard pane else { return nil }
        if let id = target.pane { return "in pane \(id)" }
        return "in session \(target.session)"
    }

    private static func joined(_ words: String?...) -> String? {
        let words = words.compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// The verb as "couldn't" takes it, the verb in the past, and what follows both.
    private struct Parts {
        let base: String
        let past: String
        let object: String?

        init(_ base: String, _ past: String, _ object: String?) {
            self.base = base
            self.past = past
            self.object = object
        }
    }

    private static func parts(of action: AgentAction) -> Parts {
        inputParts(action) ?? paneParts(action) ?? windowOrSessionParts(action)
            ?? Parts("use", "used", joined(action.tool, place(action.target)))
    }

    /// Tools that send something to a pane.
    private static func inputParts(_ action: AgentAction) -> Parts? {
        let target = action.target
        let detail = action.detail
        switch action.tool {
        case "type_text": return Parts("type", "typed", place(target))
        case "send_keys": return Parts("send keys", "sent keys", place(target))
        case "run_command": return Parts("run", "ran", joined(detail ?? "a command", place(target)))
        case "run_shortcut":
            return Parts("run", "ran", joined(detail.map { "shortcut \($0)" } ?? "a shortcut", place(target)))
        case "tmux": return Parts("run", "ran", joined("tmux", detail))
        default: return nil
        }
    }

    /// Tools that act on a pane itself.
    private static func paneParts(_ action: AgentAction) -> Parts? {
        let target = action.target
        let pane = target.pane.map { "pane \($0)" } ?? "a pane"
        let paneObject = joined(pane, place(target, naming: false))
        switch action.tool {
        case "read_pane": return Parts("read", "read", paneObject)
        case "split_pane": return Parts("split", "split", paneObject)
        case "zoom_pane":
            return action.verb == "unzoomed"
                ? Parts("unzoom", "unzoomed", paneObject) : Parts("zoom", "zoomed", paneObject)
        case "focus_pane": return Parts("focus", "focused", paneObject)
        case "close_pane": return Parts("close", "closed", paneObject)
        default: return nil
        }
    }

    private static func windowOrSessionParts(_ action: AgentAction) -> Parts? {
        let target = action.target
        let detail = action.detail
        let window = window(target).map { "window \($0)" } ?? "a window"
        switch action.tool {
        case "focus_window": return Parts("focus", "focused", window)
        case "rename_window": return Parts("rename", "renamed", joined(window, detail.map { "to \($0)" }))
        case "close_window": return Parts("close", "closed", window)
        case "new_window": return Parts("open", "opened", detail.map { "window \($0)" } ?? "a window")
        case "switch_session": return Parts("switch", "switched", "to session \(target.session)")
        case "open_session": return Parts("open", "opened", "session \(target.session)")
        case "kill_session": return Parts("end", "ended", "session \(target.session)")
        default: return nil
        }
    }
}
