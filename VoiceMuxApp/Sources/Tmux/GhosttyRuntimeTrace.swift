import Foundation

enum GhosttyRuntimeTrace {
    static let paneSwitchFlow = "tmux.paneSwitch"
    static let isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_GHOSTTY_IO"] == "1"
    private static let latencyMode = VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_LATENCY"]
    static let latencyEnabled = latencyMode == "1" || latencyMode == "minimal"
    private static let verboseLatencyEnabled = latencyMode == "1"
    static let diagnosticsEnabled = isEnabled ||
        VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_GHOSTTY_DIAGNOSTICS"] == "1"
    static let perfEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_PERF"] == "1"
    static let tmuxViewportEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_TMUX_VIEWPORT"] == "1"

    private static let latencyProbeStore = GhosttyLatencyProbeStore()
    private static let latencyMarkerAccumulator = GhosttyLatencyMarkerAccumulator()
    private static let flowTraceStore = GhosttyFlowTraceStore()

    static func nowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    /// Wall-clock nanoseconds used only to correlate VoiceMux milestones with
    /// renderer completion timestamps emitted inside libghostty. Durations
    /// continue to use the monotonic clock above.
    static func wallNanos() -> UInt64 {
        var value = timespec()
        clock_gettime(CLOCK_REALTIME, &value)
        return UInt64(value.tv_sec) * 1_000_000_000 + UInt64(value.tv_nsec)
    }

    /// Whether a launch variable turned any trace on, for a developer: their lines go to NSLog whole, terminal
    /// bytes included. Without one, Detailed Logging records the traces in `VoiceMuxLog` at debug, bytes counted.
    private static let isTracingForDeveloper = isEnabled || latencyEnabled || diagnosticsEnabled || perfEnabled
        || tmuxViewportEnabled

    static func diagnostics(_ message: @autoclosure () -> String) {
        let isDetailed = VoiceMuxLog.isDetailed
        guard diagnosticsEnabled || isDetailed else { return }
        let message = message()
        if diagnosticsEnabled { NSLog("VoiceMux diag %@", message) }
        if isDetailed { VoiceMuxLog.trace(.terminal, "diag \(message)") }
    }

    /// A line about one key or one piece of text on its way in, for a developer's VOICEMUX_TRACE_GHOSTTY_DIAGNOSTICS
    /// only: Detailed Logging records no per-key events (see `typedInput`).
    static func inputDiagnostics(_ message: @autoclosure () -> String) {
        guard diagnosticsEnabled else { return }
        NSLog("VoiceMux diag %@", message())
    }

    /// Text sent to `pane`'s terminal. VOICEMUX_TRACE_PERF logs each send; Detailed Logging only counts them, one
    /// line per burst of typing (`GhosttyInputBurstLog`), so a log never shows a password's keys or their timing.
    static func typedInput(
        pane: UUID?,
        bytes: Int,
        accepted: Bool,
        _ message: @autoclosure () -> String
    ) {
        if perfEnabled {
            let threadLabel = Thread.isMainThread ? "main" : (Thread.current.name ?? "bg")
            NSLog("VoiceMux perf t=%llu thread=%@ %@", nowNanos(), threadLabel, message())
        }
        if VoiceMuxLog.isDetailed { GhosttyBurstLogs.input.record(pane: pane, bytes: bytes, accepted: accepted) }
    }

    private static let composerPerfEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_COMPOSER_PERF"] == "1"

    /// One of the composer's layout passes, which run on every draft edit. VOICEMUX_TRACE_PERF or
    /// VOICEMUX_TRACE_COMPOSER_PERF logs each pass; Detailed Logging only sums them up per burst
    /// (`GhosttyComposerUpdateBurst`), so a log never shows the draft's typing rhythm.
    static func composerUpdatePass(evals: UInt64, startedAt: UInt64) {
        let end = nowNanos()
        if perfEnabled || composerPerfEnabled {
            let threadLabel = Thread.isMainThread ? "main" : (Thread.current.name ?? "bg")
            NSLog(
                "VoiceMux perf t=%llu thread=%@ composer.updatePass evals=%llu elapsed_ms=%@",
                end, threadLabel, evals, elapsedMilliseconds(from: startedAt, to: end)
            )
        }
        if VoiceMuxLog.isDetailed {
            GhosttyBurstLogs.composerUpdate.record(passMilliseconds: Double(end &- startedAt) / 1_000_000)
        }
    }

    /// Logs `message` with the calling thread's label when VOICEMUX_TRACE_PERF=1
    /// (some Ghostty callbacks run off the main thread); otherwise `message` is
    /// not evaluated.
    static func perf(_ message: @autoclosure () -> String) {
        let isDetailed = VoiceMuxLog.isDetailed
        guard perfEnabled || isDetailed else { return }
        let threadLabel = Thread.isMainThread ? "main" : (Thread.current.name ?? "bg")
        let message = message()
        if perfEnabled { NSLog("VoiceMux perf t=%llu thread=%@ %@", nowNanos(), threadLabel, message) }
        if isDetailed { VoiceMuxLog.trace(.terminal, "perf thread=\(threadLabel) \(message)") }
    }

    /// The start of a span a `perf` line will time: now when the line will be recorded (VOICEMUX_TRACE_PERF or
    /// Detailed Logging), else 0, which saves reading the clock.
    static func perfStart() -> UInt64 {
        perfEnabled || VoiceMuxLog.isDetailed ? nowNanos() : 0
    }

    /// Runs `body`, logging its entry thread and elapsed time when
    /// VOICEMUX_TRACE_PERF=1.
    static func perfMeasure<T>(_ label: @autoclosure () -> String, _ body: () -> T) -> T {
        guard perfEnabled else { return body() }
        let entryThread = Thread.isMainThread ? "main" : (Thread.current.name ?? "bg")
        let start = nowNanos()
        let result = body()
        NSLog(
            "VoiceMux perf t=%llu thread=%@ %@ elapsed_ms=%@",
            start,
            entryThread,
            label(),
            elapsedMilliseconds(from: start)
        )
        return result
    }

    /// A per-event latency line (each SSH read, each write), for a developer's VOICEMUX_TRACE_LATENCY=1 only.
    /// Detailed Logging keeps only milestones (`latencyMilestone`), so here `message` is not evaluated unless the
    /// verbose launch mode is on: these lines run per chunk of terminal output.
    static func latency(_ message: @autoclosure () -> String) {
        guard verboseLatencyEnabled else { return }
        NSLog("VoiceMux latency t=%llu %@", nowNanos(), message())
    }

    /// A latency milestone (a probe sent or seen): VOICEMUX_TRACE_LATENCY in either mode logs it, and Detailed
    /// Logging records it.
    static func latencyMilestone(_ message: @autoclosure () -> String) {
        let isDetailed = VoiceMuxLog.isDetailed
        guard latencyEnabled || isDetailed else { return }
        let resolvedMessage = message()
        if latencyEnabled { NSLog("VoiceMux latency t=%llu %@", nowNanos(), resolvedMessage) }
        if isDetailed { VoiceMuxLog.trace(.terminal, "latency \(resolvedMessage)") }
    }

    static func tmuxViewport(_ message: @autoclosure () -> String) {
        let isDetailed = VoiceMuxLog.isDetailed
        guard tmuxViewportEnabled || isDetailed else { return }
        let message = message()
        if tmuxViewportEnabled { NSLog("VoiceMux tmuxViewport t=%llu %@", nowNanos(), message) }
        if isDetailed { VoiceMuxLog.trace(.tmux, "viewport \(message)") }
    }

    static func viewportDescription(_ viewport: TmuxControlViewport) -> String {
        "\(viewport.columns)x\(viewport.rows) px=\(viewport.pixelWidth)x\(viewport.pixelHeight)"
    }

    static func formatTraceFields(_ fields: [String: String]) -> String {
        fields.keys.sorted().map { key in
            "\(key)=\(sanitizeTraceValue(fields[key] ?? ""))"
        }.joined(separator: " ")
    }

    private static func sanitizeTraceValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    static func flowBegin(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        startedAt: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        let timestamp = startedAt ?? nowNanos()
        flowTraceStore.begin(flow: flow, at: timestamp)
        logFlow(flow, event: event, startedAt: timestamp, at: timestamp, fields: fields())
    }

    static func flowEvent(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        let start = flowTraceStore.start(for: flow) ?? eventTimestamp
        logFlow(flow, event: event, startedAt: start, at: eventTimestamp, fields: fields())
    }

    static func flowEventIfActive(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        guard let start = flowTraceStore.start(for: flow) else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        logFlow(flow, event: event, startedAt: start, at: eventTimestamp, fields: fields())
    }

    static func flowEventSince(
        _ flow: String,
        event: String,
        startedAt: UInt64,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        logFlow(flow, event: event, startedAt: startedAt, at: eventTimestamp, fields: fields())
    }

    /// Like `flowEventIfActive`, but logs only the first occurrence of
    /// `event` per flow lifetime — for emission sites that fire
    /// repeatedly (SwiftUI view init, layout passes) where only the
    /// first occurrence is the milestone.
    static func flowEventOnce(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        guard let start = flowTraceStore.markOnce(flow: flow, event: event) else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        logFlow(flow, event: event, startedAt: start, at: eventTimestamp, fields: fields())
    }

    static func flowEnd(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        let start = flowTraceStore.end(flow: flow) ?? eventTimestamp
        logFlow(flow, event: event, startedAt: start, at: eventTimestamp, fields: fields())
    }

    static func flowEndIfActive(
        _ flow: String,
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard flowTraceEnabled else { return }
        guard let start = flowTraceStore.end(flow: flow) else { return }
        let eventTimestamp = timestamp ?? nowNanos()
        logFlow(flow, event: event, startedAt: start, at: eventTimestamp, fields: fields())
    }

    static func isFlowActive(_ flow: String) -> Bool {
        guard flowTraceEnabled else { return false }
        return flowTraceStore.start(for: flow) != nil
    }

    static func flowStartIfActive(_ flow: String) -> UInt64? {
        guard flowTraceEnabled else { return nil }
        return flowTraceStore.start(for: flow)
    }

    static func elapsedMilliseconds(from start: UInt64, to end: UInt64 = nowNanos()) -> String {
        String(format: "%.3f", Double(end &- start) / 1_000_000)
    }

    static func registerLatencyProbe(marker: String, label: String, submittedAt: UInt64? = nil) {
        guard latencyEnabled else { return }
        let timestamp = submittedAt ?? nowNanos()
        latencyProbeStore.register(marker: marker, label: label, submittedAt: timestamp)
        latencyMilestone("probe_register label=\(label) marker=\(marker)")
    }

    static func registerLatencyMarkers(in text: String, label: String, submittedAt: UInt64? = nil) {
        guard latencyEnabled else { return }
        let timestamp = submittedAt ?? nowNanos()

        for marker in latencyMarkerAccumulator.append(text) {
            registerLatencyProbe(marker: marker, label: label, submittedAt: timestamp)
        }
    }

    static func observeInboundData(_ data: Data, source: String) {
        guard latencyEnabled, !data.isEmpty else { return }

        let now = nowNanos()
        let hits = latencyProbeStore.recordHits(in: data)
        for hit in hits {
            latencyMilestone(
                "probe_hit label=\(hit.label) marker=\(hit.marker) hit=\(hit.hitCount) source=\(source) bytes=\(data.count) offset=\(hit.offset) delta_ms=\(elapsedMilliseconds(from: hit.submittedAt, to: now)) preview=\(tracePreview(data, limit: 160))"
            )
            flowEventIfActive(
                "terminal.input",
                event: "probe.hit",
                fields: [
                    "label": hit.label,
                    "marker": hit.marker,
                    "source": source,
                    "delta_ms": elapsedMilliseconds(from: hit.submittedAt, to: now),
                ],
                at: now
            )
        }
    }

    /// A key's code for a developer's trace; otherwise hidden, as key codes spell out what was typed.
    static func keyCodeLabel(_ code: Int) -> String {
        isTracingForDeveloper ? "\(code)" : "-"
    }

    /// The first bytes of `data`, escaped, for a trace line: for a developer's trace; otherwise only their count, so
    /// terminal content never reaches the log files.
    static func tracePreview(_ data: Data, limit: Int = 48) -> String {
        isTracingForDeveloper ? preview(data, limit: limit) : "[\(data.count) bytes]"
    }

    /// The first bytes of `data`, escaped.
    static func preview(_ data: Data, limit: Int = 48) -> String {
        data
            .prefix(limit)
            .map { byte in
                if byte >= 0x20, byte <= 0x7E {
                    return String(UnicodeScalar(byte))
                }

                return String(format: "\\x%02X", byte)
            }
            .joined()
    }

    static let flowTraceEnabled = perfEnabled || latencyEnabled ||
        VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_FLOWS"] == "1"

    private static func logFlow(
        _ flow: String,
        event: String,
        startedAt: UInt64,
        at timestamp: UInt64,
        fields: [String: String]
    ) {
        var parts = [
            "flow=\(flow)",
            "event=\(event)",
            "since_ms=\(elapsedMilliseconds(from: startedAt, to: timestamp))",
        ]
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            parts.append("\(key)=\(normalizeFieldValue(value))")
        }
        NSLog("VoiceMux flow t=%llu %@", timestamp, parts.joined(separator: " "))
    }

    private static func normalizeFieldValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

/// One kind of activity counted over a burst, for `GhosttyBurstLog`.
protocol GhosttyBurstTally {
    init()
    var isEmpty: Bool { get }
    /// The burst's line; `scope` is what the burst happened in, such as a pane.
    func line(scope: UUID?, reason: String) -> String
}

/// Detailed Logging's account of something that happens on every key, such as typing or the composer's layout:
/// counted over a burst and written as one line once it stops for `idleInterval` or moves to another scope. No line
/// per key, so neither a password's keys nor their rhythm reach the log.
final class GhosttyBurstLog<Tally: GhosttyBurstTally>: @unchecked Sendable {
    static var idleInterval: TimeInterval { 5 }

    private let lock = NSLock()
    private var scope: UUID?
    private var tally = Tally()
    private var generation = 0
    private let schedule: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
    private let write: @Sendable (String) -> Void

    init(
        schedule: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = { delay, work in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
        },
        write: @escaping @Sendable (String) -> Void = { VoiceMuxLog.trace(.terminal, $0) }
    ) {
        self.schedule = schedule
        self.write = write
    }

    func record(scope: UUID?, _ update: (inout Tally) -> Void) {
        let (switched, current) = lock.withLock { () -> (String?, Int) in
            let switched = self.scope != scope ? takeLine(reason: "paneSwitch") : nil
            self.scope = scope
            update(&tally)
            generation += 1
            return (switched, generation)
        }
        if let switched { write(switched) }
        schedule(Self.idleInterval) { [weak self] in self?.flush(ifStill: current) }
    }

    /// Writes the burst so far, if nothing has been recorded since `generation`.
    private func flush(ifStill generation: Int) {
        let line = lock.withLock { self.generation == generation ? takeLine(reason: "idle") : nil }
        if let line { write(line) }
    }

    /// The burst's line, and a fresh tally; the lock is held.
    private func takeLine(reason: String) -> String? {
        guard !tally.isEmpty else { return nil }
        let line = tally.line(scope: scope, reason: reason)
        tally = Tally()
        return line
    }
}

/// Keys sent to a pane's terminal: sends, bytes and sends the terminal refused.
struct GhosttyInputBurst: GhosttyBurstTally {
    var keys = 0
    var bytes = 0
    var rejected = 0

    var isEmpty: Bool { keys == 0 }

    func line(scope: UUID?, reason: String) -> String {
        "input.burst keys=\(keys) bytes=\(bytes) rejected=\(rejected) pane=\(ghosttyDiagnosticShortID(scope)) reason=\(reason)"
    }
}

/// The composer's layout passes, one per draft edit: how many, and the longest and mean main-thread time.
struct GhosttyComposerUpdateBurst: GhosttyBurstTally {
    var passes = 0
    var totalMilliseconds = 0.0
    var maxMilliseconds = 0.0

    var isEmpty: Bool { passes == 0 }

    func line(scope: UUID?, reason: String) -> String {
        let mean = totalMilliseconds / Double(max(passes, 1))
        return "composer.burst passes=\(passes) max_ms=\(String(format: "%.3f", maxMilliseconds)) "
            + "mean_ms=\(String(format: "%.3f", mean)) reason=\(reason)"
    }
}

typealias GhosttyInputBurstLog = GhosttyBurstLog<GhosttyInputBurst>
typealias GhosttyComposerUpdateBurstLog = GhosttyBurstLog<GhosttyComposerUpdateBurst>

/// The app's burst logs, which Detailed Logging writes to.
enum GhosttyBurstLogs {
    static let input = GhosttyInputBurstLog()
    static let composerUpdate = GhosttyComposerUpdateBurstLog()
}

extension GhosttyBurstLog where Tally == GhosttyInputBurst {
    func record(pane: UUID?, bytes: Int, accepted: Bool) {
        record(scope: pane) { burst in
            burst.keys += 1
            burst.bytes += bytes
            if !accepted { burst.rejected += 1 }
        }
    }
}

extension GhosttyBurstLog where Tally == GhosttyComposerUpdateBurst {
    func record(passMilliseconds: Double) {
        record(scope: nil) { burst in
            burst.passes += 1
            burst.totalMilliseconds += passMilliseconds
            burst.maxMilliseconds = max(burst.maxMilliseconds, passMilliseconds)
        }
    }
}

struct VoiceMuxTransportStartupTrace: Sendable {
    private let flowID: String?
    private let startedAt: UInt64

    init(flowID: String?, startedAt: UInt64 = GhosttyRuntimeTrace.nowNanos()) {
        self.flowID = flowID
        self.startedAt = startedAt
    }

    func event(
        _ name: String,
        fields: [String: String] = [:],
        at timestamp: UInt64 = GhosttyRuntimeTrace.nowNanos()
    ) {
        GhosttyRuntimeTrace.latency(
            "transport.startup.\(name) since_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt, to: timestamp))\(latencyFields(fields))"
        )

        if let flowID {
            GhosttyRuntimeTrace.flowEventIfActive(
                flowID,
                event: "transport.startup.\(name)",
                fields: fields,
                at: timestamp
            )
        }
    }

    func stage<T>(
        _ name: String,
        fields: [String: String] = [:],
        operation: () async throws -> T
    ) async throws -> T {
        let stageStart = GhosttyRuntimeTrace.nowNanos()
        event("\(name).begin", fields: fields, at: stageStart)

        do {
            let result = try await operation()
            let finishedAt = GhosttyRuntimeTrace.nowNanos()
            let endFields = stageFields(fields, stageStart: stageStart, finishedAt: finishedAt)
            event("\(name).end", fields: endFields, at: finishedAt)
            VoiceMuxLog.log(.info, .ssh, "startup.stage", pairs: logPairs(name, endFields, at: finishedAt))
            return result
        } catch {
            let failedAt = GhosttyRuntimeTrace.nowNanos()
            VoiceMuxLog.log(
                .error, .ssh, "startup.stageFailed",
                pairs: logPairs(name, stageFields(fields, stageStart: stageStart, finishedAt: failedAt), at: failedAt),
                error: error
            )
            var failureFields = stageFields(fields, stageStart: stageStart, finishedAt: failedAt)
            failureFields["error"] = VoiceMuxLogger.errorLabel(error)
            event("\(name).failed", fields: failureFields, at: failedAt)
            throw error
        }
    }

    /// A stage's fields for the log: its name, how long it took and since the start, then its own fields.
    private func logPairs(_ name: String, _ fields: [String: String], at timestamp: UInt64) -> [(String, String)] {
        [("stage", name), ("since_ms", GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt, to: timestamp))]
            + fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func stageFields(
        _ fields: [String: String],
        stageStart: UInt64,
        finishedAt: UInt64
    ) -> [String: String] {
        var stageFields = fields
        stageFields["elapsed_ms"] = GhosttyRuntimeTrace.elapsedMilliseconds(from: stageStart, to: finishedAt)
        return stageFields
    }

    private func latencyFields(_ fields: [String: String]) -> String {
        guard !fields.isEmpty else { return "" }

        return " " + fields
            .sorted(by: { $0.key < $1.key })
            .map { key, value in "\(key)=\(sanitizeLatencyField(value))" }
            .joined(separator: " ")
    }

    private func sanitizeLatencyField(_ value: String) -> String {
        value
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

enum GhosttyTmuxActionTrace {
    enum Action: Equatable, Sendable {
        case newWindow
        case splitPane

        var flow: String {
            switch self {
            case .newWindow:
                "tmux.newWindow"
            case .splitPane:
                "tmux.splitPane"
            }
        }

    }

    static func traceActiveTopologyFlows(
        event: String,
        fields: @autoclosure () -> [String: String] = [:],
        at timestamp: UInt64? = nil
    ) {
        guard GhosttyRuntimeTrace.flowTraceEnabled else { return }

        var resolvedFields: [String: String]?
        for action in [Action.newWindow, .splitPane] where GhosttyRuntimeTrace.isFlowActive(action.flow) {
            if resolvedFields == nil {
                resolvedFields = fields()
            }
            GhosttyRuntimeTrace.flowEventIfActive(
                action.flow,
                event: event,
                fields: resolvedFields ?? [:],
                at: timestamp
            )
        }
    }
}

final class GhosttyFlowTraceStore: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: [String: UInt64] = [:]
    private var onceEvents: Set<String> = []

    func begin(flow: String, at timestamp: UInt64) {
        lock.withLock {
            starts[flow] = timestamp
            clearOnceEventsLocked(flow: flow)
        }
    }

    func start(for flow: String) -> UInt64? {
        lock.withLock {
            starts[flow]
        }
    }

    func end(flow: String) -> UInt64? {
        lock.withLock {
            clearOnceEventsLocked(flow: flow)
            return starts.removeValue(forKey: flow)
        }
    }

    /// First occurrence of `event` for an active flow: returns the
    /// flow's start time exactly once per flow lifetime, nil after
    /// (and always nil for inactive flows). A new `begin` re-arms.
    func markOnce(flow: String, event: String) -> UInt64? {
        lock.withLock {
            guard let start = starts[flow] else { return nil }
            guard onceEvents.insert("\(flow)#\(event)").inserted else { return nil }
            return start
        }
    }

    private func clearOnceEventsLocked(flow: String) {
        let prefix = "\(flow)#"
        onceEvents = onceEvents.filter { !$0.hasPrefix(prefix) }
    }
}

final class GhosttyLatencyMarkerAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let prefix = "__VOICEMUX_LATENCY_"
    private let maxBufferedCharacters: Int
    private var buffer = ""

    init(maxBufferedCharacters: Int = 256) {
        self.maxBufferedCharacters = max(32, maxBufferedCharacters)
    }

    func append(_ text: String) -> [String] {
        lock.withLock {
            appendLocked(text)
        }
    }

    private func appendLocked(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }

        buffer.append(text)
        var markers: [String] = []

        while true {
            guard let prefixRange = buffer.range(of: prefix) else {
                preservePossiblePrefixSuffix()
                return markers
            }

            if prefixRange.lowerBound > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<prefixRange.lowerBound)
            }

            let markerBodyStart = buffer.index(buffer.startIndex, offsetBy: prefix.count)
            guard let markerEnd = buffer[markerBodyStart...].range(of: "__")?.upperBound else {
                trimUnclosedMarkerIfNeeded()
                return markers
            }

            markers.append(String(buffer[buffer.startIndex..<markerEnd]))
            buffer.removeSubrange(buffer.startIndex..<markerEnd)
        }
    }

    private func preservePossiblePrefixSuffix() {
        let suffixLength = min(buffer.count, prefix.count - 1)
        buffer = String(buffer.suffix(suffixLength))
    }

    private func trimUnclosedMarkerIfNeeded() {
        guard buffer.count > maxBufferedCharacters else { return }
        buffer = String(buffer.suffix(maxBufferedCharacters))
    }
}

final class GhosttyLatencyProbeStore: @unchecked Sendable {
    struct Hit {
        let marker: String
        let label: String
        let submittedAt: UInt64
        let hitCount: Int
        let offset: Int
    }

    private struct Probe {
        let marker: String
        let markerData: Data
        let label: String
        let submittedAt: UInt64
        var hitCount: Int
    }

    private let lock = NSLock()
    private var probes: [String: Probe] = [:]
    private var recentData = Data()

    func register(marker: String, label: String, submittedAt: UInt64) {
        lock.withLock {
            probes[marker] = Probe(
                marker: marker,
                markerData: Data(marker.utf8),
                label: label,
                submittedAt: submittedAt,
                hitCount: 0
            )
        }
    }

    func recordHits(in data: Data) -> [Hit] {
        lock.withLock {
            var hits: [Hit] = []
            var searchableData = recentData
            let previousByteCount = searchableData.count
            searchableData.append(data)

            for marker in probes.keys.sorted() {
                guard var probe = probes[marker] else { continue }
                guard let range = searchableData.range(of: probe.markerData) else { continue }
                guard range.upperBound > previousByteCount else { continue }

                probe.hitCount += 1
                probes[marker] = probe
                hits.append(
                    Hit(
                        marker: probe.marker,
                        label: probe.label,
                        submittedAt: probe.submittedAt,
                        hitCount: probe.hitCount,
                        offset: max(0, range.lowerBound - previousByteCount)
                    )
                )
            }

            if let maxMarkerLength = probes.values.map(\.markerData.count).max(), maxMarkerLength > 1 {
                recentData = searchableData.suffix(maxMarkerLength - 1)
            } else {
                recentData.removeAll(keepingCapacity: true)
            }

            return hits
        }
    }
}
