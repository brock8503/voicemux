import Foundation
import OSLog
import SwiftUI
import UIKit

/// Settings' "Export Logs": one file the user can AirDrop or save. A .txt with this device's header, the log ring
/// (`VoiceMuxLogStore`, this launch and those before it, oldest first), the reconnect log and the open sessions by
/// name; or a .zip of that and MetricKit's diagnostic payloads when there are any. The text is scrubbed again on
/// the way out, though every line of the ring already was.
enum VoiceMuxLogExport {
    struct Export {
        let url: URL
        /// The text's first line and whether it holds a launch line, for UI tests; with
        /// `VOICEMUX_UI_TESTING_LOG_MARKERS` (strings a UI test typed, one per line), how many the ring or the
        /// text holds.
        let summary: String
    }

    /// Whether the Export Logs button exposes `Export.summary`, which only UI tests read: a simulated session's, or a
    /// live one's that gives markers to count (a live run can't set `VOICEMUX_UI_TESTING`, which simulates the server).
    static var exposesSummary: Bool {
        let environment = VoiceMuxProcessEnvironment.current
        return environment["VOICEMUX_UI_TESTING"] == "1" || environment["VOICEMUX_UI_TESTING_LOG_MARKERS"] != nil
    }

    @MainActor static func make(
        sessions: [String],
        store: VoiceMuxLogStore = VoiceMuxLogger.shared.store,
        metricKit: VoiceMuxMetricKitSubscriber = .shared,
        date: Date = Date()
    ) throws -> Export {
        let (text, ring) = scrubbedText(sessions: sessions, store: store, date: date)
        var summary = (text.split(separator: "\n").first.map(String.init) ?? "")
            + (text.contains(" info app launch ") ? "; launch" : "; no launch")
        if let markers = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING_LOG_MARKERS"] {
            let found = markers.split(separator: "\n").filter { ring.contains($0) || text.contains($0) }
            summary += "; \(found.count) markers"
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceMux-logs-\(stamp(date))", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let textURL = folder.appendingPathComponent("VoiceMux-logs-\(stamp(date)).txt")
        try text.write(to: textURL, atomically: true, encoding: .utf8)

        let payloads = metricKit.files()
        guard !payloads.isEmpty else { return Export(url: textURL, summary: summary) }
        for payload in payloads {
            try FileManager.default.copyItem(at: payload, to: folder.appendingPathComponent(payload.lastPathComponent))
        }
        return Export(url: try zip(folder), summary: summary)
    }

    /// The scrubbed text `make` writes, without writing a file: what shake-to-report attaches as logs.
    @MainActor static func reportText(
        sessions: [String],
        store: VoiceMuxLogStore = VoiceMuxLogger.shared.store,
        date: Date = Date()
    ) -> String {
        scrubbedText(sessions: sessions, store: store, date: date).text
    }

    /// The export's text and the ring it was built from.
    @MainActor private static func scrubbedText(
        sessions: [String],
        store: VoiceMuxLogStore,
        date: Date
    ) -> (text: String, ring: String) {
        store.flush()
        let ring = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let text = text(
            header: VoiceMuxLaunchHeader.current,
            date: date,
            sessions: sessions,
            ring: ring,
            systemLogFallback: ring.isEmpty ? systemLogLines() : [],
            reconnectLog: VoiceMuxReconnectLog.shared.formatted()
        )
        return (text, ring)
    }

    /// The export's text: the header, then each part under its title, all scrubbed.
    static func text(
        header: VoiceMuxLaunchHeader,
        date: Date,
        sessions: [String],
        ring: String,
        systemLogFallback: [String],
        reconnectLog: String,
        redactor: AgentSecretRedactor = AgentSecretRedactor()
    ) -> String {
        let headerText = [
            "VoiceMux logs",
            "App: \(header.appVersion) (\(header.build))",
            "GhosttyKit: \(header.ghosttyKit)",
            "System: \(header.systemVersion)",
            "Device: \(header.deviceModel)",
            "Locale: \(header.locale)",
            "Prepare microphone early: \(header.prepareMicrophoneEarly ? "on" : "off")",
            "Exported: \(VoiceMuxLogger.timestamp(date))",
        ].joined(separator: "\n")
        var sections: [(String, String)] = [
            ("Open sessions", sessions.isEmpty ? "None" : sessions.joined(separator: "\n")),
            ("Log", ring.isEmpty ? "Nothing logged" : ring.trimmingCharacters(in: .newlines)),
        ]
        if !systemLogFallback.isEmpty {
            sections.append(("System log (this launch)", systemLogFallback.joined(separator: "\n")))
        }
        sections.append(("Reconnects", reconnectLog))
        let body = sections.map { title, content in "== \(title) ==\n\(content)" }
        return redactor.scrub(([headerText] + body).joined(separator: "\n\n")) + "\n"
    }

    /// This launch's lines from our subsystem, for when the ring can't be read.
    static func systemLogLines(limit: Int = 3000) -> [String] {
        let subsystem = Bundle.main.bundleIdentifier ?? "io.github.brock8503.voicemux"
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(matching: NSPredicate(format: "subsystem == %@", subsystem))
        else { return ["The system log couldn't be read."] }
        let lines = entries.compactMap { entry -> String? in
            guard let log = entry as? OSLogEntryLog else { return nil }
            return "\(VoiceMuxLogger.timestamp(log.date)) \(log.category) \(log.composedMessage)"
        }
        return Array(lines.suffix(limit))
    }

    /// Removes the log ring and MetricKit's payloads, as Settings' Clear Logs does.
    static func clear(
        store: VoiceMuxLogStore = VoiceMuxLogger.shared.store,
        metricKit: VoiceMuxMetricKitSubscriber = .shared
    ) {
        store.clear()
        for payload in metricKit.files() { try? FileManager.default.removeItem(at: payload) }
    }

    /// `folder` zipped, by the system's own zipping for upload, into the temporary directory.
    private static func zip(_ folder: URL) throws -> URL {
        var zipped: URL?
        var failure: (any Error)?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { url in
            let destination = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".zip")
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: url, to: destination)
                zipped = destination
            } catch {
                failure = error
            }
        }
        if let error = coordinationError ?? failure { throw error }
        guard let zipped else { throw CocoaError(.fileWriteUnknown) }
        return zipped
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}

/// The open sessions, one line each, for Export Logs: set where the root model is.
private struct VoiceMuxLogExportSessionsKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> [String] = { [] }
}

extension EnvironmentValues {
    var logExportSessions: @MainActor () -> [String] {
        get { self[VoiceMuxLogExportSessionsKey.self] }
        set { self[VoiceMuxLogExportSessionsKey.self] = newValue }
    }
}

/// The system share sheet for one file.
struct VoiceMuxShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
