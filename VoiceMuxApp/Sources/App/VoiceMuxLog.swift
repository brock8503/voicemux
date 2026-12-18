import Foundation
import OSLog

/// What part of the app a log line is about.
enum VoiceMuxLogCategory: String, CaseIterable, Sendable {
    /// Lifecycle, scene phase, memory warnings, thermal state, low power.
    case app
    /// Connect, the auth method chosen, handshake, keepalive, disconnect reasons, prewarm.
    case ssh
    /// Control-mode attach, command errors, %exit, layout changes, resizes, subscriptions.
    case tmux
    /// Drops, backoff, attempts, what a reconnect kept and restored.
    case reconnect
    /// Surfaces created and destroyed, sizes, full redraws, hydration.
    case terminal
    case dictation
    /// The conversation's state, connects and disconnects, tool calls by name, approvals.
    case agent
    /// Audio session category and activation, route changes, interruptions.
    case audio
    /// Servers added, edited and removed, by their local id; config reloads.
    case settings
    /// Screen changes: home, server, pane, drawer, settings.
    case ui
}

enum VoiceMuxLogLevel: Int, Comparable, Sendable {
    case debug, info, warning, error

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .warning: "warning"
        case .error: "error"
        }
    }
}

/// The app's diagnostic log: each event goes to `os.Logger` and to the ring of files in Application Support/Logs
/// that Export Logs shares, so the last launch and the minutes before a crash survive.
///
/// Privacy is the logger's, not each caller's: an event's name is a `StaticString`, so nothing can be interpolated
/// into it, and each field value is scrubbed by `AgentSecretRedactor`, made one line and cut to `maxValueLength`,
/// so terminal content, a draft or a transcript can't pass whole. Callers log names, ids, sizes, timings and
/// errors; never terminal content, keystrokes, drafts, transcripts, agent speech, the clipboard or file contents,
/// and never a server's host, address, user name or display name (which is often its host): a server is its id.
///
/// info and above are always recorded; debug only while Detailed Logging is on (`VoiceMuxLogSettings`).
enum VoiceMuxLog {
    static func debug(_ category: VoiceMuxLogCategory, _ event: StaticString, _ fields: KeyValuePairs<String, Any> = [:]) {
        VoiceMuxLogger.shared.log(.debug, category, event, fields)
    }

    static func info(_ category: VoiceMuxLogCategory, _ event: StaticString, _ fields: KeyValuePairs<String, Any> = [:]) {
        VoiceMuxLogger.shared.log(.info, category, event, fields)
    }

    static func warning(
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        _ fields: KeyValuePairs<String, Any> = [:],
        error: (any Error)? = nil
    ) {
        VoiceMuxLogger.shared.log(.warning, category, event, fields, error: error)
    }

    static func error(
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        _ fields: KeyValuePairs<String, Any> = [:],
        error: (any Error)? = nil
    ) {
        VoiceMuxLogger.shared.log(.error, category, event, fields, error: error)
    }

    /// An event whose fields are built at run time, as a startup trace's are.
    static func log(
        _ level: VoiceMuxLogLevel,
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        pairs: [(String, String)],
        error: (any Error)? = nil
    ) {
        VoiceMuxLogger.shared.log(level, category, event, pairs: pairs, error: error)
    }

    /// A line of GhosttyRuntimeTrace's, recorded at debug while Detailed Logging is on. Its text is scrubbed and cut
    /// like a field value; the trace replaces terminal bytes with their count before it gets here.
    static func trace(_ category: VoiceMuxLogCategory, _ line: @autoclosure () -> String) {
        VoiceMuxLogger.shared.trace(category, line())
    }

    /// Whether debug lines are recorded now.
    static var isDetailed: Bool { VoiceMuxLogSettings.shared.isDetailed }

    /// Writes what is buffered to disk, as the app goes to the background or ends.
    static func flush() { VoiceMuxLogger.shared.store.flush() }
}

/// Formats, scrubs and records events. `shared` writes to the app's Logs folder; tests make their own.
final class VoiceMuxLogger: @unchecked Sendable {
    static let shared = VoiceMuxLogger(store: VoiceMuxLogStore(directory: VoiceMuxLogStore.defaultDirectory))

    /// The longest a field value is kept, in characters.
    static let maxValueLength = 256

    let store: VoiceMuxLogStore
    private let settings: VoiceMuxLogSettings
    private let now: @Sendable () -> Date
    private let redactor = AgentSecretRedactor()
    private let loggers: [VoiceMuxLogCategory: Logger]

    init(
        store: VoiceMuxLogStore,
        settings: VoiceMuxLogSettings = .shared,
        subsystem: String = Bundle.main.bundleIdentifier ?? "io.github.brock8503.voicemux",
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.settings = settings
        self.now = now
        loggers = Dictionary(uniqueKeysWithValues: VoiceMuxLogCategory.allCases.map {
            ($0, Logger(subsystem: subsystem, category: $0.rawValue))
        })
    }

    func log(
        _ level: VoiceMuxLogLevel,
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        _ fields: KeyValuePairs<String, Any>,
        error: (any Error)? = nil
    ) {
        log(level, category, event, pairs: fields.map { ($0.key, "\($0.value)") }, error: error)
    }

    func log(
        _ level: VoiceMuxLogLevel,
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        pairs fields: [(String, String)],
        error: (any Error)? = nil
    ) {
        #if DEBUG
        VoiceMuxLogTestTap.shared.record(event, fields)
        #endif
        guard level > .debug || settings.isDetailed else { return }
        var pairs = fields
        if let error { pairs += Self.errorFields(error) }
        record(level, category, message: "\(event)" + pairs.map { " \($0.0)=\(value($0.1))" }.joined())
    }

    func trace(_ category: VoiceMuxLogCategory, _ line: String) {
        guard settings.isDetailed else { return }
        record(.debug, category, message: value(line, quoted: false, limit: 1024))
    }

    /// One line as it is written to the file: `ISO8601ms level category message`.
    func line(_ level: VoiceMuxLogLevel, _ category: VoiceMuxLogCategory, message: String) -> String {
        "\(Self.timestamp(now())) \(level.label) \(category.rawValue) \(message)"
    }

    private func record(_ level: VoiceMuxLogLevel, _ category: VoiceMuxLogCategory, message: String) {
        let logger = loggers[category]
        switch level {
        case .debug: logger?.debug("\(message, privacy: .public)")
        case .info: logger?.info("\(message, privacy: .public)")
        case .warning: logger?.warning("\(message, privacy: .public)")
        case .error: logger?.error("\(message, privacy: .public)")
        }
        store.append(line(level, category, message: message))
    }

    /// `raw` scrubbed, on one line, cut to `limit`, and quoted when it holds a space or a quote.
    private func value(_ raw: String, quoted: Bool = true, limit: Int = VoiceMuxLogger.maxValueLength) -> String {
        var text = redactor.scrub(raw)
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
        text = String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(Character.init))
        if text.count > limit { text = String(text.prefix(limit)) + "…" }
        guard quoted, text.isEmpty || text.contains(where: { $0 == " " || $0 == "\"" || $0 == "=" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// An error as domain, code, type and, for an enum, its case, then each underlying error the same way. Never its
    /// description: an SSH, NIO or URLSession error's can name a host, an address, a URL or a user, and the app's
    /// own can quote a tmux command or a path.
    static func errorFields(_ error: any Error) -> [(String, String)] {
        var fields: [(String, String)] = []
        var current: (any Error)? = error
        var depth = 0
        while let error = current, depth < 4 {
            let ns = error as NSError
            let prefix = depth == 0 ? "error" : "underlying\(depth)"
            fields.append(("\(prefix)_domain", ns.domain))
            fields.append(("\(prefix)_code", "\(ns.code)"))
            fields.append(("\(prefix)_type", "\(type(of: error))"))
            if let name = caseName(error) { fields.append(("\(prefix)_case", name)) }
            current = ns.userInfo[NSUnderlyingErrorKey] as? any Error
                ?? (ns.userInfo[NSMultipleUnderlyingErrorsKey] as? [any Error])?.first
            depth += 1
        }
        return fields
    }

    /// An error as its type and, for an enum, its case (`SSHTmuxControlTransportError.closed`), for a trace line
    /// that records what failed without the error's description.
    static func errorLabel(_ error: any Error) -> String {
        "\(type(of: error))" + (caseName(error).map { ".\($0)" } ?? "")
    }

    /// An enum error's case name, without what the case carries; nil for anything else, or for a name that isn't a
    /// plain identifier, as a custom description might be.
    private static func caseName(_ error: any Error) -> String? {
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return nil }
        let name = mirror.children.first?.label ?? "\(error)"
        return name.range(of: "^[A-Za-z_][A-Za-z0-9_]{0,63}$", options: .regularExpression) == nil ? nil : name
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }
}

#if DEBUG
/// For UI tests (VOICEMUX_UI_TESTING): the last of the events they count, whatever their level, with a number
/// each, so a test reads what happened since a number it saw (`terminal.log.events`). Only names, ids, sizes and
/// timings, as the log itself holds.
final class VoiceMuxLogTestTap: @unchecked Sendable {
    static let shared = VoiceMuxLogTestTap(
        isEnabled: VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1"
    )

    /// The events the redraw tests, the lost-picture tests and the island test count.
    static let events: Set<String> = [
        "clientSize.sent", "pane.resized", "pane.scaled", "pane.cleared", "pane.clearOnAlternateScreen", "pane.renderHoldTimedOut", "redraw.settled", "redraw.position",
        "redraw.place", "grid.restFollowedHistory", "grid.resetSkipped", "grid.pinned", "grid.pinReturned",
        "grid.limitShown", "pane.clearWakeCapped",
        "redraw.holdFailed", "redraw.holdSkipped",
        "anchor.restored", "anchor.reapplied", "anchor.found", "anchor.released", "anchor.skipped",
        "anchor.awaiting", "anchor.stable",
        "pane.slid", "pane.slideAnimated",
        "clientSize.policy",
        "kittyImage.notReceived", "kittyImage.restoreLost", "fit.held", "fit.released", "fit.timeout", "fit.veilEnded", "kittyImages.carried", "kittyImages.carrySkipped",
        "kittyImages.restoredFromDisk", "kittyImages.restoreSkipped", "passthrough.foreignCut",
        "pane.paused", "pane.switched", "pane.presentationFailed", "pane.firstFrameSlow",
        "pane.firstFrameNearSize", "pane.firstFrameMismatch",
        "prepare.requested",
        "tmuxKeys.read", "agentStatus.started",
        "tmuxFeed.slow"
    ]
    /// How many lines are kept; the oldest go first.
    static let limit = 2500

    let isEnabled: Bool
    private let lock = NSLock()
    private var lines: [String] = []
    private var count = 0

    init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }

    func record(_ event: StaticString, _ fields: [(String, String)]) {
        guard isEnabled else { return }
        let name = "\(event)"
        guard Self.events.contains(name) else { return }
        let values = fields.map { " \($0.0)=\($0.1.replacingOccurrences(of: " ", with: "_"))" }.joined()
        lock.withLock {
            count += 1
            let msec = Int(ProcessInfo.processInfo.systemUptime * 1000) % 10_000_000
            lines.append("\(count) \(name) ms=\(msec)\(values)")
            if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
        }
    }

    /// The number of the last event recorded, 0 before the first.
    var lastNumber: Int {
        lock.withLock { count }
    }

    /// The kept lines, oldest first, one per line: `<number> <event> key=value…`.
    var text: String {
        lock.withLock { lines.joined(separator: "\n") }
    }
}
#endif

/// Settings' Detailed Logging: debug lines are recorded until `detailedUntil`, which turning it on sets 24 hours
/// ahead, so it turns itself off.
final class VoiceMuxLogSettings: @unchecked Sendable {
    static let shared = VoiceMuxLogSettings(defaults: .standard)
    static let duration: TimeInterval = 24 * 60 * 60
    private static let key = "VoiceMuxLog.detailedLoggingUntil"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var until: Date?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        until = defaults.object(forKey: Self.key) as? Date
    }

    var isDetailed: Bool { isDetailed(at: Date()) }

    func isDetailed(at date: Date) -> Bool {
        lock.withLock { until.map { date < $0 } ?? false }
    }

    var detailedUntil: Date? { lock.withLock { until } }

    func setDetailed(_ on: Bool, now: Date = Date()) {
        let next = on ? now.addingTimeInterval(Self.duration) : nil
        lock.withLock { until = next }
        defaults.set(next, forKey: Self.key)
    }
}

/// The ring of log files: newline-delimited lines, a new file once one passes `maxFileBytes`, the oldest dropped
/// past `maxFiles`. Written on a serial queue, off the main thread.
final class VoiceMuxLogStore: @unchecked Sendable {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
    }

    let directory: URL
    let maxFileBytes: Int
    let maxFiles: Int
    private let queue = DispatchQueue(label: "io.github.brock8503.voicemux.log", qos: .utility)
    private var handle: FileHandle?
    private var currentBytes = 0
    private var sequence = 0

    init(directory: URL, maxFileBytes: Int = 2_000_000, maxFiles: Int = 5) {
        self.directory = directory
        self.maxFileBytes = maxFileBytes
        self.maxFiles = maxFiles
    }

    func append(_ line: String) {
        let data = Data((line + "\n").utf8)
        queue.async { [self] in
            if handle == nil || currentBytes + data.count > maxFileBytes { rotate() }
            guard let handle else { return }
            do {
                try handle.write(contentsOf: data)
                currentBytes += data.count
            } catch {
                self.handle = nil
            }
        }
    }

    /// Everything written so far is on disk once this returns.
    func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    /// The log files, oldest first.
    func files() -> [URL] {
        queue.sync { logFiles() }
    }

    /// Removes every log file; the next line starts a new one.
    func clear() {
        queue.sync {
            try? handle?.close()
            handle = nil
            for file in logFiles() { try? FileManager.default.removeItem(at: file) }
        }
    }

    private func logFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Starts a new file, named for when it began so names sort oldest first, and drops the oldest past `maxFiles`.
    private func rotate() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        sequence += 1
        let stamp = String(format: "%013.0f-%04d", Date().timeIntervalSince1970 * 1000, sequence % 10_000)
        let url = directory.appendingPathComponent("voicemux-\(stamp).log")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let next = try? FileHandle(forWritingTo: url) else { return }
        handle = next
        currentBytes = 0
        let files = logFiles()
        for file in files.dropLast(maxFiles) { try? FileManager.default.removeItem(at: file) }
    }
}
